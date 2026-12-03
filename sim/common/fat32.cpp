// ============================================================================
// Mirage 64 — FAT32 on the PC side (sim/common/fat32.cpp)
// ============================================================================
#include "fat32.h"

#include <algorithm>
#include <cctype>
#include <cstring>
#include <map>

#include "sd_card.h"

namespace {
uint16_t Get16(const uint8_t* p) { return uint16_t(p[0] | p[1] << 8); }
uint32_t Get32(const uint8_t* p) { return uint32_t(p[0] | p[1] << 8 | p[2] << 16 | uint32_t(p[3]) << 24); }
void Put16(uint8_t* p, uint32_t v) { p[0] = uint8_t(v); p[1] = uint8_t(v >> 8); }
void Put32(uint8_t* p, uint32_t v) { for (int i = 0; i < 4; ++i) p[i] = uint8_t(v >> (8 * i)); }
constexpr uint32_t kEoc = 0x0FFFFFFF;          // end of chain
constexpr uint8_t kAttrDir = 0x10, kAttrVolume = 0x08, kAttrLfn = 0x0F;
// Files we create get this date: 2026-01-01, 00:00 (the Mirage 64 has no clock yet).
constexpr uint16_t kDate = ((2026 - 1980) << 9) | (1 << 5) | 1;
}  // namespace

// ---------------------------------------------------------------- devices ---
FileDevice::~FileDevice() {
    if (f_) std::fclose(f_);
}

bool FileDevice::Open(const std::string& path) {
    f_ = std::fopen(path.c_str(), "r+b");
    if (!f_) return false;
    std::fseek(f_, 0, SEEK_END);
    blocks_ = uint64_t(std::ftell(f_)) / 512;
    return true;
}

bool FileDevice::Read(uint64_t b, uint8_t* d) {
    if (b >= blocks_) return false;
    std::fseek(f_, long(b * 512), SEEK_SET);
    return std::fread(d, 1, 512, f_) == 512;
}

bool FileDevice::Write(uint64_t b, const uint8_t* d) {
    if (b >= blocks_) return false;
    std::fseek(f_, long(b * 512), SEEK_SET);
    const bool ok = std::fwrite(d, 1, 512, f_) == 512;
    std::fflush(f_);
    return ok;
}

bool SdCardDevice::Read(uint64_t b, uint8_t* d) { return card_.ReadBlock(b, d); }
bool SdCardDevice::Write(uint64_t b, const uint8_t* d) { return card_.WriteBlock(b, d); }
uint64_t SdCardDevice::Blocks() const { return card_.Blocks(); }

// ----------------------------------------------------------------- format ---
bool CreateCardImage(const std::string& path, int megabytes, std::string* error, int cluster_kb) {
    if (megabytes < 40) megabytes = 40;          // FAT32 needs >= 65525 clusters
    const uint64_t total = uint64_t(megabytes) * 2048;
    std::FILE* f = std::fopen(path.c_str(), "wb");
    if (!f) {
        if (error) *error = "can't create " + path;
        return false;
    }
    // A sparse file: only the blocks we write take disk space.
    std::fseek(f, long(total * 512 - 1), SEEK_SET);
    std::fputc(0, f);
    std::fclose(f);

    FileDevice dev;
    if (!dev.Open(path)) return false;
    uint8_t b[512];

    // MBR: one partition, type $0C (FAT32, LBA), from block 2048 to the end.
    const uint32_t part = 2048, size = uint32_t(total - part);
    std::memset(b, 0, 512);
    uint8_t* pe = b + 446;
    pe[0] = 0x00; pe[1] = 0xFE; pe[2] = 0xFF; pe[3] = 0xFF;    // (CHS fields unused: LBA)
    pe[4] = 0x0C; pe[5] = 0xFE; pe[6] = 0xFF; pe[7] = 0xFF;
    Put32(pe + 8, part);
    Put32(pe + 12, size);
    b[510] = 0x55; b[511] = 0xAA;
    dev.Write(0, b);

    // Cluster size: 512 bytes up to 128 MB (>= 65525 clusters), then larger.
    uint32_t spc = 1;
    while (uint64_t(size) / spc > 4000000 && spc < 64) spc *= 2;
    if (cluster_kb > 0) spc = uint32_t(cluster_kb) * 2;
    if (uint64_t(size) / spc < 65525 + 64) {
        if (error) *error = "too few clusters for FAT32: a bigger card or smaller clusters";
        return false;
    }
    const uint32_t reserved = 32, nfats = 2;
    const uint32_t fat_blocks = (size - reserved + 128 * spc + nfats - 1) / (128 * spc + nfats);
    const uint32_t clusters = (size - reserved - nfats * fat_blocks) / spc;

    // The boot block (BPB): where everything is.
    std::memset(b, 0, 512);
    b[0] = 0xEB; b[1] = 0x58; b[2] = 0x90;
    std::memcpy(b + 3, "MIRAGE64", 8);
    Put16(b + 11, 512);
    b[13] = uint8_t(spc);
    Put16(b + 14, reserved);
    b[16] = uint8_t(nfats);
    b[21] = 0xF8;                                // media: fixed disk
    Put16(b + 24, 63); Put16(b + 26, 255);
    Put32(b + 28, part);                         // hidden blocks (before the partition)
    Put32(b + 32, size);
    Put32(b + 36, fat_blocks);
    Put32(b + 44, 2);                            // root directory: cluster 2
    Put16(b + 48, 1);                            // FSInfo: block 1
    Put16(b + 50, 6);                            // backup boot block: block 6
    b[64] = 0x80; b[66] = 0x29;
    Put32(b + 67, 0x4D363421);                   // volume serial number
    std::memcpy(b + 71, "MIRAGE64   ", 11);
    std::memcpy(b + 82, "FAT32   ", 8);
    b[510] = 0x55; b[511] = 0xAA;
    dev.Write(part, b);
    dev.Write(part + 6, b);

    // FSInfo: free clusters (all but the root's), where to look for the next one.
    std::memset(b, 0, 512);
    Put32(b + 0, 0x41615252);
    Put32(b + 484, 0x61417272);
    Put32(b + 488, clusters - 1);
    Put32(b + 492, 3);
    Put32(b + 508, 0xAA550000);
    dev.Write(part + 1, b);
    dev.Write(part + 7, b);

    // The FATs: entries 0 and 1 are reserved, 2 = the root directory (one cluster).
    std::memset(b, 0, 512);
    for (uint32_t i = 0; i < nfats; ++i) {
        const uint64_t fat = part + reserved + uint64_t(i) * fat_blocks;
        for (uint32_t k = 1; k < fat_blocks; ++k) dev.Write(fat + k, b);
        uint8_t first[512] = {};
        Put32(first + 0, 0x0FFFFFF8);
        Put32(first + 4, 0x0FFFFFFF);
        Put32(first + 8, kEoc);
        dev.Write(fat, first);
    }
    // The root directory: empty but for the volume label.
    const uint64_t data = part + reserved + uint64_t(nfats) * fat_blocks;
    for (uint32_t k = 0; k < spc; ++k) {
        std::memset(b, 0, 512);
        if (k == 0) {
            std::memcpy(b, "MIRAGE64   ", 11);
            b[11] = kAttrVolume;
            Put16(b + 24, kDate);
        }
        dev.Write(data + k, b);
    }
    return true;
}

// ------------------------------------------------------------------ mount ---
bool Fat32::Mount() {
    uint8_t b[512];
    if (!dev_.Read(0, b)) return Fail("can't read the card");
    if (b[510] != 0x55 || b[511] != 0xAA) return Fail("not formatted (no boot signature)");
    part_ = 0;
    if (std::memcmp(b + 82, "FAT32   ", 8) != 0) {             // not a bare FAT32 volume: a partition table
        for (int i = 0; i < 4; ++i) {
            const uint8_t* pe = b + 446 + 16 * i;
            if (pe[4] == 0x0B || pe[4] == 0x0C) { part_ = Get32(pe + 8); break; }
        }
        if (!part_) return Fail("no FAT32 partition (format the card as FAT32)");
        if (!dev_.Read(part_, b)) return Fail("can't read the boot block");
    }
    if (Get16(b + 11) != 512) return Fail("only 512-byte blocks are supported");
    spc_ = b[13];
    nfats_ = b[16];
    fat_blocks_ = Get32(b + 36);
    root_ = Get32(b + 44);
    if (!spc_ || !fat_blocks_ || Get16(b + 17) != 0) return Fail("not FAT32");
    fat_start_ = part_ + Get16(b + 14);
    fsinfo_ = part_ + Get16(b + 48);
    data_start_ = fat_start_ + uint64_t(nfats_) * fat_blocks_;
    const uint64_t total = Get32(b + 32);
    clusters_ = uint32_t((total - (data_start_ - part_)) / spc_);
    free_ = 0xFFFFFFFF;
    next_free_ = 2;
    if (dev_.Read(fsinfo_, b) && Get32(b) == 0x41615252) {
        free_ = Get32(b + 488);
        next_free_ = Get32(b + 492);
        if (next_free_ < 2 || next_free_ >= clusters_ + 2) next_free_ = 2;
    }
    return true;
}

// -------------------------------------------------------------------- FAT ---
uint32_t Fat32::FatGet(uint32_t c) {
    uint8_t b[512];
    if (!dev_.Read(fat_start_ + c / 128, b)) return kEoc;
    return Get32(b + (c % 128) * 4) & 0x0FFFFFFF;
}

bool Fat32::FatSet(uint32_t c, uint32_t value) {
    uint8_t b[512];
    for (uint32_t i = 0; i < nfats_; ++i) {                    // every copy of the FAT
        const uint64_t blk = fat_start_ + uint64_t(i) * fat_blocks_ + c / 128;
        if (!dev_.Read(blk, b)) return false;
        uint8_t* p = b + (c % 128) * 4;
        Put32(p, (Get32(p) & 0xF0000000) | (value & 0x0FFFFFFF));
        if (!dev_.Write(blk, b)) return false;
    }
    return true;
}

bool Fat32::ZeroCluster(uint32_t c) {
    uint8_t z[512] = {};
    for (uint32_t k = 0; k < spc_; ++k)
        if (!dev_.Write(ClusterBlock(c) + k, z)) return false;
    return true;
}

uint32_t Fat32::Allocate(uint32_t after) {
    for (uint32_t n = 0; n < clusters_; ++n) {
        const uint32_t c = 2 + (next_free_ - 2 + n) % clusters_;
        if (FatGet(c) != 0) continue;
        FatSet(c, kEoc);
        if (after) FatSet(after, c);
        next_free_ = c + 1 < clusters_ + 2 ? c + 1 : 2;
        if (free_ != 0xFFFFFFFF && free_) --free_;
        return c;
    }
    return 0;                                                   // full
}

void Fat32::FreeChain(uint32_t c) {
    while (c >= 2 && c < 0x0FFFFFF8) {
        const uint32_t next = FatGet(c);
        FatSet(c, 0);
        if (free_ != 0xFFFFFFFF) ++free_;
        c = next;
    }
}

bool Fat32::UpdateFsInfo() {
    uint8_t b[512];
    if (!dev_.Read(fsinfo_, b) || Get32(b) != 0x41615252) return true;   // (no FSInfo: nothing to keep)
    Put32(b + 488, free_);
    Put32(b + 492, next_free_);
    return dev_.Write(fsinfo_, b);
}

// ------------------------------------------------------------ directories ---
bool Fat32::ToShortName(const std::string& name, char out[11]) {
    std::memset(out, ' ', 11);
    if (name.empty() || name == "." || name == "..") {
        if (name == "." || name == "..") { std::memcpy(out, name.c_str(), name.size()); return true; }
        return false;
    }
    const size_t dot = name.find_last_of('.');
    const std::string base = dot == std::string::npos ? name : name.substr(0, dot);
    const std::string ext = dot == std::string::npos ? "" : name.substr(dot + 1);
    if (base.empty() || base.size() > 8 || ext.size() > 3) return false;
    auto ok = [](char ch) { return std::isalnum(static_cast<unsigned char>(ch)) || std::strchr("!#$%&'()-@^_`{}~", ch); };
    for (size_t i = 0; i < base.size(); ++i) {
        if (!ok(base[i])) return false;
        out[i] = char(std::toupper(static_cast<unsigned char>(base[i])));
    }
    for (size_t i = 0; i < ext.size(); ++i) {
        if (!ok(ext[i])) return false;
        out[8 + i] = char(std::toupper(static_cast<unsigned char>(ext[i])));
    }
    return true;
}

std::string Fat32::FromShortName(const uint8_t* raw) {
    std::string base(reinterpret_cast<const char*>(raw), 8), ext(reinterpret_cast<const char*>(raw) + 8, 3);
    while (!base.empty() && base.back() == ' ') base.pop_back();
    while (!ext.empty() && ext.back() == ' ') ext.pop_back();
    if (!base.empty() && uint8_t(base[0]) == 0x05) base[0] = char(0xE5);
    return ext.empty() ? base : base + "." + ext;
}

// Entry `index` of a directory (following its cluster chain). end = no more entries.
bool Fat32::ReadEntry(uint32_t dir, uint32_t index, uint8_t* e, bool* end) {
    const uint32_t per_cluster = spc_ * 16;
    uint32_t c = dir;
    for (uint32_t skip = index / per_cluster; skip > 0; --skip) {
        c = FatGet(c);
        if (c < 2 || c >= 0x0FFFFFF8) { *end = true; return true; }
    }
    uint8_t b[512];
    const uint32_t in = index % per_cluster;
    if (!dev_.Read(ClusterBlock(c) + in / 16, b)) return false;
    std::memcpy(e, b + (in % 16) * 32, 32);
    *end = e[0] == 0x00;
    return true;
}

bool Fat32::WriteEntry(const Loc& loc, const uint8_t* e) {
    const uint32_t per_cluster = spc_ * 16;
    uint32_t c = loc.cluster;
    for (uint32_t skip = loc.index / per_cluster; skip > 0; --skip) c = FatGet(c);
    uint8_t b[512];
    const uint32_t in = loc.index % per_cluster;
    const uint64_t blk = ClusterBlock(c) + in / 16;
    if (!dev_.Read(blk, b)) return false;
    std::memcpy(b + (in % 16) * 32, e, 32);
    return dev_.Write(blk, b);
}

bool Fat32::Find(uint32_t dir, const char name[11], uint8_t* e, Loc* loc) {
    for (uint32_t i = 0;; ++i) {
        bool end = false;
        if (!ReadEntry(dir, i, e, &end) || end) return false;
        if (e[0] == 0xE5 || e[11] == kAttrLfn || (e[11] & kAttrVolume)) continue;
        if (std::memcmp(e, name, 11) == 0) {
            if (loc) *loc = Loc{dir, i};
            return true;
        }
    }
}

// A free entry in a directory; the directory grows by a cluster when it's full.
bool Fat32::FreeSlot(uint32_t dir, Loc* loc) {
    uint8_t e[32];
    uint32_t i = 0;
    for (;; ++i) {
        bool end = false;
        if (!ReadEntry(dir, i, e, &end)) return false;
        if (end && (i % (spc_ * 16)) == 0 && i > 0) {
            // i is past the last cluster: does the chain have another cluster?
            uint32_t c = dir;
            for (uint32_t k = 1; k < i / (spc_ * 16); ++k) c = FatGet(c);
            if (FatGet(c) >= 0x0FFFFFF8) {
                const uint32_t n = Allocate(c);
                if (!n) return Fail("the card is full");
                ZeroCluster(n);
            }
            *loc = Loc{dir, i};
            return true;
        }
        if (end || e[0] == 0xE5) {
            *loc = Loc{dir, i};
            return true;
        }
    }
}

// "/GAMES/PACMAN.PRG" -> the directory it's in, and "PACMAN.PRG".
// dir_cluster (if not null): the path itself as a directory.
bool Fat32::Resolve(const std::string& path, uint32_t* parent, std::string* leaf, uint32_t* dir_cluster) {
    std::vector<std::string> parts;
    std::string part;
    for (char ch : path + "/") {
        if (ch == '/' || ch == '\\') {
            if (!part.empty()) parts.push_back(part);
            part.clear();
        } else {
            part += ch;
        }
    }
    uint32_t dir = root_;
    for (size_t i = 0; i + 1 < parts.size(); ++i) {
        char sn[11];
        uint8_t e[32];
        if (!ToShortName(parts[i], sn) || !Find(dir, sn, e, nullptr) || !(e[11] & kAttrDir))
            return Fail("no directory " + parts[i]);
        dir = uint32_t(Get16(e + 20)) << 16 | Get16(e + 26);
        if (dir == 0) dir = root_;
    }
    if (parent) *parent = dir;
    if (leaf) *leaf = parts.empty() ? "" : parts.back();
    if (dir_cluster) {
        if (parts.empty()) { *dir_cluster = root_; return true; }
        char sn[11];
        uint8_t e[32];
        if (!ToShortName(parts.back(), sn) || !Find(dir, sn, e, nullptr) || !(e[11] & kAttrDir))
            return Fail("no directory " + parts.back());
        *dir_cluster = uint32_t(Get16(e + 20)) << 16 | Get16(e + 26);
        if (*dir_cluster == 0) *dir_cluster = root_;
    }
    return true;
}

// ------------------------------------------------------------- operations ---
bool Fat32::List(const std::string& dir_path, std::vector<Entry>& out) {
    out.clear();
    uint32_t dir;
    if (!Resolve(dir_path, nullptr, nullptr, &dir)) return false;
    uint8_t e[32];
    for (uint32_t i = 0;; ++i) {
        bool end = false;
        if (!ReadEntry(dir, i, e, &end)) return Fail("can't read the directory");
        if (end) break;
        if (e[0] == 0xE5 || e[11] == kAttrLfn || (e[11] & kAttrVolume) || e[0] == '.') continue;
        Entry en;
        en.name = FromShortName(e);
        en.dir = e[11] & kAttrDir;
        en.size = Get32(e + 28);
        en.cluster = uint32_t(Get16(e + 20)) << 16 | Get16(e + 26);
        out.push_back(en);
    }
    return true;
}

bool Fat32::Stat(const std::string& path, Entry& out) {
    uint32_t parent;
    std::string leaf;
    char sn[11];
    uint8_t e[32];
    if (!Resolve(path, &parent, &leaf, nullptr)) return false;
    if (!ToShortName(leaf, sn)) return Fail("not a valid 8.3 name: " + leaf);
    if (!Find(parent, sn, e, nullptr)) return Fail(leaf + ": not found");
    out.name = FromShortName(e);
    out.dir = e[11] & kAttrDir;
    out.size = Get32(e + 28);
    out.cluster = uint32_t(Get16(e + 20)) << 16 | Get16(e + 26);
    return true;
}

bool Fat32::ReadFile(const std::string& path, std::vector<uint8_t>& out) {
    Entry en;
    if (!Stat(path, en)) return false;
    if (en.dir) return Fail(path + " is a directory");
    out.clear();
    uint32_t c = en.cluster;
    uint8_t b[512];
    while (out.size() < en.size) {
        if (c < 2 || c >= 0x0FFFFFF8) return Fail(path + ": the cluster chain is shorter than the file");
        for (uint32_t k = 0; k < spc_ && out.size() < en.size; ++k) {
            if (!dev_.Read(ClusterBlock(c) + k, b)) return Fail("read error");
            out.insert(out.end(), b, b + std::min<size_t>(512, en.size - out.size()));
        }
        c = FatGet(c);
    }
    return true;
}

bool Fat32::WriteFile(const std::string& path, const std::vector<uint8_t>& data) {
    uint32_t parent;
    std::string leaf;
    char sn[11];
    uint8_t e[32];
    Loc loc;
    if (!Resolve(path, &parent, &leaf, nullptr)) return false;
    if (!ToShortName(leaf, sn)) return Fail("not a valid 8.3 name: " + leaf);
    if (Find(parent, sn, e, &loc)) {                            // replace: free the old clusters
        if (e[11] & kAttrDir) return Fail(leaf + " is a directory");
        FreeChain(uint32_t(Get16(e + 20)) << 16 | Get16(e + 26));
    } else {
        if (!FreeSlot(parent, &loc)) return false;
        std::memset(e, 0, 32);
        std::memcpy(e, sn, 11);
        e[11] = 0x20;                                           // "archive": a normal file
        Put16(e + 16, kDate);
        Put16(e + 18, kDate);
        Put16(e + 24, kDate);
    }
    uint32_t first = 0, last = 0;
    uint8_t b[512];
    for (size_t pos = 0; pos < data.size();) {
        const uint32_t c = Allocate(last);
        if (!c) {
            FreeChain(first);
            UpdateFsInfo();
            return Fail("the card is full");
        }
        if (!first) first = c;
        last = c;
        for (uint32_t k = 0; k < spc_; ++k) {
            std::memset(b, 0, 512);
            const size_t n = std::min<size_t>(512, data.size() - std::min(pos, data.size()));
            if (n) std::memcpy(b, data.data() + pos, n);
            dev_.Write(ClusterBlock(c) + k, b);
            pos += n;
        }
    }
    Put16(e + 20, first >> 16);
    Put16(e + 26, first & 0xFFFF);
    Put32(e + 28, uint32_t(data.size()));
    WriteEntry(loc, e);
    return UpdateFsInfo();
}

bool Fat32::MakeDir(const std::string& path) {
    uint32_t parent;
    std::string leaf;
    char sn[11];
    uint8_t e[32];
    Loc loc;
    if (!Resolve(path, &parent, &leaf, nullptr)) return false;
    if (!ToShortName(leaf, sn)) return Fail("not a valid 8.3 name: " + leaf);
    if (Find(parent, sn, e, nullptr)) return Fail(leaf + " already exists");
    if (!FreeSlot(parent, &loc)) return false;
    const uint32_t c = Allocate(0);
    if (!c) return Fail("the card is full");
    ZeroCluster(c);
    // "." (this directory) and ".." (the parent; 0 = the root)
    uint8_t b[512] = {};
    std::memset(b, ' ', 11);
    b[0] = '.';
    b[11] = kAttrDir;
    Put16(b + 20, c >> 16);
    Put16(b + 26, c & 0xFFFF);
    std::memset(b + 32, ' ', 11);
    b[32] = '.';
    b[33] = '.';
    b[32 + 11] = kAttrDir;
    const uint32_t up = parent == root_ ? 0 : parent;
    Put16(b + 32 + 20, up >> 16);
    Put16(b + 32 + 26, up & 0xFFFF);
    Put16(b + 24, kDate);
    Put16(b + 32 + 24, kDate);
    dev_.Write(ClusterBlock(c), b);
    std::memset(e, 0, 32);
    std::memcpy(e, sn, 11);
    e[11] = kAttrDir;
    Put16(e + 16, kDate);
    Put16(e + 24, kDate);
    Put16(e + 20, c >> 16);
    Put16(e + 26, c & 0xFFFF);
    WriteEntry(loc, e);
    return UpdateFsInfo();
}

bool Fat32::Remove(const std::string& path) {
    uint32_t parent;
    std::string leaf;
    char sn[11];
    uint8_t e[32];
    Loc loc;
    if (!Resolve(path, &parent, &leaf, nullptr)) return false;
    if (!ToShortName(leaf, sn) || !Find(parent, sn, e, &loc)) return Fail(leaf + ": not found");
    const uint32_t c = uint32_t(Get16(e + 20)) << 16 | Get16(e + 26);
    if (e[11] & kAttrDir) {
        std::vector<Entry> inside;
        uint8_t x[32];
        for (uint32_t i = 2;; ++i) {
            bool end = false;
            if (!ReadEntry(c, i, x, &end) || end) break;
            if (x[0] != 0xE5) return Fail(leaf + ": the directory isn't empty");
        }
    }
    FreeChain(c);
    e[0] = 0xE5;                                               // "deleted"
    WriteEntry(loc, e);
    return UpdateFsInfo();
}

bool Fat32::Rename(const std::string& path, const std::string& new_name) {
    uint32_t parent;
    std::string leaf;
    char sn[11], nn[11];
    uint8_t e[32], other[32];
    Loc loc;
    if (!Resolve(path, &parent, &leaf, nullptr)) return false;
    if (!ToShortName(leaf, sn) || !Find(parent, sn, e, &loc)) return Fail(leaf + ": not found");
    if (!ToShortName(new_name, nn)) return Fail("not a valid 8.3 name: " + new_name);
    if (Find(parent, nn, other, nullptr)) return Fail(new_name + " already exists");
    std::memcpy(e, nn, 11);
    return WriteEntry(loc, e);
}

uint64_t Fat32::FreeBytes() {
    if (free_ == 0xFFFFFFFF) {
        free_ = 0;
        for (uint32_t c = 2; c < clusters_ + 2; ++c)
            if (FatGet(c) == 0) ++free_;
    }
    return uint64_t(free_) * spc_ * 512;
}

// ------------------------------------------------------------------ check ---
std::string Fat32::Check() {
    std::string report;
    // Read the whole FAT once.
    std::vector<uint32_t> fat(clusters_ + 2);
    uint8_t b[512];
    for (uint32_t blk = 0; blk < fat_blocks_; ++blk) {
        if (!dev_.Read(fat_start_ + blk, b)) return "can't read the FAT";
        for (uint32_t i = 0; i < 128 && blk * 128 + i < fat.size(); ++i) fat[blk * 128 + i] = Get32(b + i * 4) & 0x0FFFFFFF;
    }
    std::vector<uint8_t> used(fat.size(), 0);
    auto chain = [&](uint32_t c, const std::string& who) -> uint32_t {
        uint32_t n = 0;
        while (c >= 2 && c < 0x0FFFFFF8) {
            if (c >= fat.size()) { report += who + ": chain leaves the disk\n"; break; }
            if (used[c]) { report += who + ": cluster " + std::to_string(c) + " is used twice\n"; break; }
            used[c] = 1;
            ++n;
            c = fat[c];
        }
        return n;
    };
    // Walk every directory from the root.
    std::vector<std::pair<uint32_t, std::string>> dirs{{root_, "/"}};
    chain(root_, "/");
    while (!dirs.empty()) {
        auto [dir, name] = dirs.back();
        dirs.pop_back();
        uint8_t e[32];
        for (uint32_t i = 0;; ++i) {
            bool end = false;
            if (!ReadEntry(dir, i, e, &end) || end) break;
            if (e[0] == 0xE5 || e[11] == kAttrLfn || (e[11] & kAttrVolume) || e[0] == '.') continue;
            const std::string path = name + FromShortName(e);
            const uint32_t c = uint32_t(Get16(e + 20)) << 16 | Get16(e + 26);
            const uint32_t n = chain(c, path);
            if (e[11] & kAttrDir) {
                dirs.push_back({c, path + "/"});
            } else {
                const uint32_t want = (Get32(e + 28) + ClusterBytes() - 1) / ClusterBytes();
                if (n != want)
                    report += path + ": " + std::to_string(n) + " clusters for " + std::to_string(Get32(e + 28)) +
                              " bytes (should be " + std::to_string(want) + ")\n";
            }
        }
    }
    uint32_t free_count = 0, lost = 0;
    for (uint32_t c = 2; c < fat.size(); ++c) {
        if (fat[c] == 0) ++free_count;
        else if (!used[c]) ++lost;
    }
    if (lost) report += std::to_string(lost) + " lost clusters (allocated, but in no file)\n";
    if (free_ != 0xFFFFFFFF && free_ != free_count)
        report += "FSInfo says " + std::to_string(free_) + " free clusters, the FAT has " + std::to_string(free_count) + "\n";
    // The FAT copies must agree.
    for (uint32_t i = 1; i < nfats_; ++i) {
        uint8_t a[512], c[512];
        for (uint32_t blk = 0; blk < fat_blocks_; ++blk) {
            dev_.Read(fat_start_ + blk, a);
            dev_.Read(fat_start_ + uint64_t(i) * fat_blocks_ + blk, c);
            if (std::memcmp(a, c, 512) != 0) {
                report += "the two FAT copies differ (block " + std::to_string(blk) + ")\n";
                break;
            }
        }
    }
    return report;
}

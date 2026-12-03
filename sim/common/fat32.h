// ============================================================================
// Mirage 64 — FAT32 on the PC side (sim/common/fat32.h)
// ============================================================================
// The same filesystem the Mirage 64's kernel uses on its SD card, for the
// tools around it: creating card images, the lab bench's SD card panel, the
// m64 command-line tool, and the tests (files the 6502 writes are read back
// here, and the other way round).
//
// FAT32 in one paragraph: the disk is cut into CLUSTERS (here 1 or more
// 512-byte blocks). The FAT ("file allocation table") has one 32-bit entry per
// cluster: 0 = free, else the NEXT cluster of the same file, or >= $0FFFFFF8 =
// "end of file". A file is a chain of clusters; a directory is a file full of
// 32-byte entries (an 8.3 name, attributes, first cluster, size). The root
// directory starts at the cluster named in the boot block (the "BPB").
//
// Cards are made like a PC formats them: a partition table (MBR) with one FAT32
// partition starting at block 2048 (1 MB, aligned for flash), two copies of the
// FAT, an FSInfo block that remembers the free space. Cards formatted without a
// partition table ("superfloppy") are read too.
// ============================================================================
#pragma once

#include <cstdint>
#include <cstdio>
#include <string>
#include <vector>

class SdCard;

// Anything that reads/writes 512-byte blocks.
struct BlockDevice {
    virtual ~BlockDevice() = default;
    virtual bool Read(uint64_t block, uint8_t* data) = 0;
    virtual bool Write(uint64_t block, const uint8_t* data) = 0;
    virtual uint64_t Blocks() const = 0;
};

// A disk image file.
class FileDevice : public BlockDevice {
public:
    ~FileDevice() override;
    bool Open(const std::string& path);       // existing image, read/write
    bool Read(uint64_t block, uint8_t* data) override;
    bool Write(uint64_t block, const uint8_t* data) override;
    uint64_t Blocks() const override { return blocks_; }

private:
    std::FILE* f_ = nullptr;
    uint64_t blocks_ = 0;
};

// The card in the virtual socket (same image, through the card).
class SdCardDevice : public BlockDevice {
public:
    explicit SdCardDevice(SdCard& card) : card_(card) {}
    bool Read(uint64_t block, uint8_t* data) override;
    bool Write(uint64_t block, const uint8_t* data) override;
    uint64_t Blocks() const override;

private:
    SdCard& card_;
};

// Make a new, empty, formatted card image of `megabytes` (at least 40).
// cluster_kb: 0 = automatic (512 bytes on small cards); real 4-32 GB cards use 32.
bool CreateCardImage(const std::string& path, int megabytes, std::string* error, int cluster_kb = 0);

class Fat32 {
public:
    explicit Fat32(BlockDevice& dev) : dev_(dev) {}

    // Find the partition and read the boot block. false: not FAT32 (see Error()).
    bool Mount();
    const std::string& Error() const { return error_; }

    struct Entry {
        std::string name;                      // "HELLO.PRG" (8.3, as stored)
        bool dir = false;
        uint32_t size = 0;
        uint32_t cluster = 0;
    };
    // Paths are from the root: "/", "GAMES", "/GAMES/PACMAN.PRG" (case doesn't matter).
    bool List(const std::string& dir_path, std::vector<Entry>& out);
    bool Stat(const std::string& path, Entry& out);
    bool ReadFile(const std::string& path, std::vector<uint8_t>& out);
    bool WriteFile(const std::string& path, const std::vector<uint8_t>& data);   // create or replace
    bool MakeDir(const std::string& path);
    bool Remove(const std::string& path);       // a file, or an empty directory
    bool Rename(const std::string& path, const std::string& new_name);   // same directory

    uint64_t FreeBytes();
    uint32_t ClusterBytes() const { return spc_ * 512; }
    // A consistency check, like fsck: every chain vs. its file size, no two files
    // sharing a cluster, no lost clusters, FSInfo's free count. "" = all good.
    std::string Check();

    // "hello.prg" -> "HELLO   PRG" (11 bytes); false if it isn't a valid 8.3 name.
    static bool ToShortName(const std::string& name, char out[11]);
    static std::string FromShortName(const uint8_t* raw);

private:
    struct Loc { uint32_t cluster = 0; uint32_t index = 0; };   // a directory entry's position
    bool Fail(const std::string& why) { error_ = why; return false; }
    uint64_t ClusterBlock(uint32_t c) const { return data_start_ + uint64_t(c - 2) * spc_; }
    uint32_t FatGet(uint32_t c);
    bool FatSet(uint32_t c, uint32_t value);
    uint32_t Allocate(uint32_t after);           // a free cluster, linked after `after` (0: new chain)
    void FreeChain(uint32_t c);
    bool ZeroCluster(uint32_t c);
    bool ReadEntry(uint32_t dir_cluster, uint32_t index, uint8_t* e, bool* end);
    bool WriteEntry(const Loc& loc, const uint8_t* e);
    bool Find(uint32_t dir_cluster, const char name[11], uint8_t* e, Loc* loc);
    bool FreeSlot(uint32_t dir_cluster, Loc* loc);
    bool Resolve(const std::string& path, uint32_t* parent, std::string* leaf, uint32_t* dir_cluster);
    bool UpdateFsInfo();

    BlockDevice& dev_;
    std::string error_;
    uint64_t part_ = 0, fat_start_ = 0, data_start_ = 0, fsinfo_ = 0;
    uint32_t spc_ = 1, fat_blocks_ = 0, nfats_ = 2, root_ = 2, clusters_ = 0;
    uint32_t free_ = 0xFFFFFFFF, next_free_ = 2;
};

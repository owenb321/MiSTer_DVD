// dvd_udf.h — a minimal, read-only UDF (ECMA-167 / OSTA UDF 1.02-2.01) reader.
//
// Exists for DVD-VR recorder discs (dvd_vr.*), which are UDF-only: no ISO9660, so
// neither the core's reader nor dvd_detect can see their files. MiSTer's kernel has
// no UDF driver (CONFIG_UDF_FS is absent from MiSTer_defconfig), so a loop mount is
// not an option and the filesystem is read here, in userspace.
//
// Scope is deliberately narrow, and every limit REFUSES rather than guesses:
//   - one partition map: Type-1 (DVD-RAM) or Sparable (DVD-RW: a set-top
//     recorder's -RW VR disc carries one, measured 2026-12-20 -- see
//     docs/dvd_vr.md §3). A Sparable map is Type-1 plus a sparing table that moves
//     whole packets to spare blocks; every remap in it is applied, to metadata and
//     file data alike;
//   - the other Type-2 maps are refused by name: Virtual/VAT (sequentially written
//     -R VR) and Metadata (UDF 2.50, Blu-ray) -- misreading either would serve
//     garbage sectors to the decoder, which is worse than a clear "unsupported"
//     line in the log;
//   - 2048-byte logical blocks only.
//
// Reference: VideoLAN libudfread (LGPL-2.1+), which is also this module's test
// oracle (tools/build_vr_oracles.sh builds its udfls/udfcat). Beyond libudfread,
// this reader follows allocation-extent CONTINUATIONS (extent type 3, needed for a
// heavily edited, very fragmented VRO) and honours extent types 1/2 (allocated-not-
// recorded / not-allocated read as zeros), both of which libudfread ignores.
//
// All I/O goes through a caller-supplied sector reader, so an image file (pread)
// and an optical drive (SG_IO READ(10)) share one code path.

#ifndef MISTER_DVD_UDF_H
#define MISTER_DVD_UDF_H

#include <stdint.h>

// Read `count` 2048-byte sectors at absolute `lba` into `buf`. Return 0 on success.
typedef int (*udf_read_fn)(void *ctx, uint32_t lba, uint32_t count, uint8_t *buf);

// One run of a file's data. `lba` is ABSOLUTE (partition start already added).
// recorded = 0 for extent types 1/2: the run exists in the file but reads as zeros.
typedef struct
{
	uint64_t file_sector;   // first file-relative sector of this run
	uint32_t lba;
	uint32_t count;         // sectors
	uint8_t  recorded;
} udf_extent;

typedef struct
{
	uint64_t    size;       // bytes (ECMA information length)
	udf_extent *ext;        // malloc'd; NULL for an in-ICB (embedded) file
	uint32_t    n_ext;
	uint8_t    *inline_data;   // malloc'd; embedded file data, else NULL
	uint8_t     is_dir;
} udf_file;

// One sparing-table remap: the packet at partition block `orig` lives at the
// ABSOLUTE sector `mapped` (UDF 2.01 §2.2.12).
typedef struct
{
	uint32_t orig;
	uint32_t mapped;
} udf_spare;

typedef struct
{
	udf_read_fn rd;
	void       *ctx;
	uint32_t    total_sectors;  // 0 if unknown (AVDP fallback at N-1 / N-257 skipped)
	uint32_t    part_start;     // absolute LBA of partition block 0
	uint32_t    part_len;       // sectors
	uint16_t    part_ref;       // partition reference number of the (Type-1 or Sparable) map
	uint16_t    spare_plen;     // Sparable packet length in blocks; 0 = a Type-1 volume
	uint32_t    n_spare;        // remapped packets in `spare`
	udf_spare  *spare;          // malloc'd, sorted by orig; release with udf_unmount
	uint8_t     root_icb[16];   // long_ad of the root directory's ICB
	char        err[96];        // why the last call failed (for the log)
} udf_vol;

// Recognise and mount the volume. Returns 1 on success; 0 = not UDF at all (no
// AVDP -- not an error, just "not ours"); -1 = UDF but unsupported/corrupt (see
// v->err). `v` is overwritten without being freed: udf_unmount a mounted volume
// before mounting over it. A failed mount leaves nothing to free.
int udf_mount(udf_vol *v, udf_read_fn rd, void *ctx, uint32_t total_sectors);

// Release what udf_mount allocated (the sparing remaps). Safe on a zeroed or an
// already-unmounted volume, and after a failed mount.
void udf_unmount(udf_vol *v);

// Look a path up from the root ("DVD_RTAV/VR_MANGR.IFO"; '/'-separated, compared
// case-insensitively, as a UDF name is on the disc). Returns 1 and fills `out`
// (release with udf_file_free), 0 if not found, -1 on an error (see v->err).
int udf_lookup(udf_vol *v, const char *path, udf_file *out);

// Read `count` whole sectors of a file starting at file-relative sector `sector`.
// Sectors past the end of the file, and unrecorded runs, read as zeros.
// Returns 0 on success, -1 on a device read error.
int udf_file_read(udf_vol *v, const udf_file *f, uint64_t sector, uint32_t count, uint8_t *buf);

// Map one file-relative sector to its absolute LBA. Returns 1 if recorded (fills
// *lba and *run = sectors that stay contiguous from here), 0 if it reads as zeros.
int udf_file_map(const udf_file *f, uint64_t sector, uint32_t *lba, uint32_t *run);

void udf_file_free(udf_file *f);

#endif

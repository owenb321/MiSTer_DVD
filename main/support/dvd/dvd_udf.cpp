// dvd_udf.cpp — see dvd_udf.h.
//
// Offsets are ECMA-167 3rd edition (volume structure part 3, file structure part 4)
// as profiled by OSTA UDF 2.01; they match libudfread's ecma167.c field for field.
// Everything on a UDF volume is LITTLE-endian (the opposite of the DVD-VR IFO).

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <stdint.h>
#include <stdarg.h>

#include "dvd_udf.h"

#define UDF_BS           2048
#define UDF_MAX_VDS      64          // descriptors scanned per volume descriptor sequence
#define UDF_MAX_AED      256         // allocation-extent continuations followed per file
#define UDF_MAX_DIR      (4u << 20)  // largest directory we will read (bytes)
#define UDF_MAX_DEPTH    8

// ECMA-167 tag identifiers
enum
{
	TAG_PVD  = 1, TAG_AVDP = 2, TAG_PD = 5, TAG_LVD = 6, TAG_TD = 8,
	TAG_FSD  = 256, TAG_FID = 257, TAG_AED = 258, TAG_FE = 261, TAG_EFE = 266,
};

static inline uint16_t le16(const uint8_t *p) { return (uint16_t)(p[0] | (p[1] << 8)); }
static inline uint32_t le32(const uint8_t *p)
{
	return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}
static inline uint64_t le64(const uint8_t *p) { return (uint64_t)le32(p) | ((uint64_t)le32(p + 4) << 32); }

static void set_err(udf_vol *v, const char *fmt, ...)
{
	va_list ap;
	va_start(ap, fmt);
	vsnprintf(v->err, sizeof(v->err), fmt, ap);
	va_end(ap);
}

// Descriptor tag (ECMA 3/7.2): the checksum is the byte sum of the 16-byte tag
// with its own byte (offset 4) left out. The CRC over the body is NOT checked --
// libudfread does not either, and recorders are not uniformly careful about it.
static int tag_id(const uint8_t *p)
{
	uint8_t sum = 0;
	for (int i = 0; i < 16; i++) if (i != 4) sum += p[i];
	if (sum != p[4]) return -1;
	return le16(p);
}

static int read_abs(udf_vol *v, uint32_t lba, uint8_t *buf)
{
	if (v->rd(v->ctx, lba, 1, buf)) { set_err(v, "read error at LBA %u", lba); return -1; }
	return 0;
}

// Partition block -> absolute LBA. *run = how many blocks from `lb` on stay
// contiguous on the disc: to the end of a remapped packet, or up to the next
// remapped packet (UINT32_MAX when nothing further is remapped). On a Type-1
// volume every block is part_start + lb.
static uint32_t part_abs(const udf_vol *v, uint32_t lb, uint32_t *run)
{
	*run = UINT32_MAX;
	if (!v->n_spare) return v->part_start + lb;

	uint32_t plen = v->spare_plen;
	uint32_t pkt  = lb - lb % plen;
	// First remap whose packet starts at or after pkt (the table is sorted by orig).
	uint32_t lo = 0, hi = v->n_spare;
	while (lo < hi)
	{
		uint32_t mid = (lo + hi) / 2;
		if (v->spare[mid].orig < pkt) lo = mid + 1; else hi = mid;
	}
	if (lo < v->n_spare && v->spare[lo].orig == pkt)
	{
		*run = plen - (lb - pkt);
		return v->spare[lo].mapped + (lb - pkt);
	}
	if (lo < v->n_spare) *run = v->spare[lo].orig - lb;
	return v->part_start + lb;
}

static int read_part(udf_vol *v, uint32_t lb, uint8_t *buf)
{
	if (lb >= v->part_len) { set_err(v, "block %u outside the partition (%u)", lb, v->part_len); return -1; }
	uint32_t run;
	return read_abs(v, part_abs(v, lb, &run), buf);
}

// ---------------------------------------------------------------------------
// Volume
// ---------------------------------------------------------------------------

// Scan one volume descriptor sequence for the Partition + Logical Volume
// descriptors. Returns 1 when both were found.
static int scan_vds(udf_vol *v, uint32_t loc, uint32_t len_bytes, uint8_t *pd, uint8_t *lvd)
{
	uint8_t buf[UDF_BS];
	int have_pd = 0, have_lvd = 0;
	uint32_t n = len_bytes / UDF_BS;
	if (n > UDF_MAX_VDS) n = UDF_MAX_VDS;

	for (uint32_t i = 0; i < n; i++)
	{
		if (v->rd(v->ctx, loc + i, 1, buf)) break;
		int id = tag_id(buf);
		if (id == TAG_PD && !have_pd)   { memcpy(pd, buf, UDF_BS);  have_pd = 1; }
		if (id == TAG_LVD && !have_lvd) { memcpy(lvd, buf, UDF_BS); have_lvd = 1; }
		if (id == TAG_TD || (have_pd && have_lvd)) break;
	}
	return have_pd && have_lvd;
}

// A Type-2 map names itself with an entity identifier (1 flag byte + 23 chars).
static int is_sparable(const uint8_t *map)
{
	return !strncmp((const char *)map + 5, "*UDF Sparable Partition", 23);
}

static const char *type2_reason(const uint8_t *map)
{
	const char *ident = (const char *)map + 5;
	if (!strncmp(ident, "*UDF Virtual Partition", 22))
		return "virtual partition / VAT (DVD-R) is not supported";
	if (!strncmp(ident, "*UDF Metadata Partition", 23))
		return "metadata partition (UDF 2.50) is not supported";
	return "unknown type-2 partition map";
}

static int spare_cmp(const void *a, const void *b)
{
	uint32_t x = ((const udf_spare *)a)->orig, y = ((const udf_spare *)b)->orig;
	return x < y ? -1 : x > y;
}

// Sparable partition map (UDF 2.01 §2.2.9), 64 bytes:
//   +36 volume sequence number, +38 partition number, +40 packet length (blocks),
//   +42 number of sparing tables (1..4), +44 size of each table (bytes),
//   +48 table locations (absolute sectors, uint32 each).
// Sparing table (§2.2.12): tag (identifier 0), +16 entity "*UDF Sparing Table",
//   +48 reallocation table length (entries, uint16), +52 sequence number, +56
//   entries of { original location (partition block of a packet), mapped location
//   (absolute sector) }. Original 0xFFFFFFF0 = spare available, 0xFFFFFFF1 = spare
//   defective: neither remaps anything.
// Every copy should be identical; the valid one with the highest sequence number
// wins. With no valid copy the remaps are unknown, so the volume is refused: a
// remapped packet read in place would be stale data, served as video.
static int load_sparing(udf_vol *v, const uint8_t *map)
{
	uint16_t plen  = le16(map + 40);
	uint8_t  ntab  = map[42];
	uint32_t tsize = le32(map + 44);
	if (!plen) { set_err(v, "sparable map with packet length 0"); return -1; }
	if (!ntab || ntab > 4) { set_err(v, "sparable map with %u sparing tables", ntab); return -1; }
	// The entry count is a uint16, so no valid table is larger than this.
	const uint32_t tmax = 56 + 65535u * 8;
	if (tsize < 56) { set_err(v, "sparing table size %u", tsize); return -1; }
	if (tsize > tmax) tsize = tmax;
	uint32_t nsec = (tsize + UDF_BS - 1) / UDF_BS;

	uint8_t *tab = (uint8_t *)malloc((size_t)nsec * UDF_BS);
	if (!tab) { set_err(v, "out of memory"); return -1; }
	int best = -1;
	uint32_t best_seq = 0;
	udf_spare *sp = NULL;
	uint32_t nsp = 0;

	for (int t = 0; t < ntab; t++)
	{
		uint32_t loc = le32(map + 48 + 4 * t);
		if (v->rd(v->ctx, loc, nsec, tab)) continue;   // a damaged copy: try the next
		if (tag_id(tab) != 0 || strncmp((const char *)tab + 17, "*UDF Sparing Table", 18)) continue;
		uint32_t n = le16(tab + 48);
		if (56 + n * 8 > tsize) continue;
		uint32_t seq = le32(tab + 52);
		if (best >= 0 && seq <= best_seq) continue;

		udf_spare *ns = (udf_spare *)malloc((n ? n : 1) * sizeof(udf_spare));
		if (!ns) { free(tab); free(sp); set_err(v, "out of memory"); return -1; }
		uint32_t k = 0;
		for (uint32_t i = 0; i < n; i++)
		{
			uint32_t orig = le32(tab + 56 + 8 * i), mapped = le32(tab + 60 + 8 * i);
			if (orig >= 0xFFFFFFF0u) continue;
			if (orig % plen || (v->total_sectors && (uint64_t)mapped + plen > v->total_sectors))
			{
				// Not a packet start, or a spare off the disc: this copy is damaged.
				k = UINT32_MAX;
				break;
			}
			ns[k].orig = orig;
			ns[k].mapped = mapped;
			k++;
		}
		if (k == UINT32_MAX) { free(ns); continue; }
		free(sp);
		sp = ns;
		nsp = k;
		best = t;
		best_seq = seq;
	}
	free(tab);
	if (best < 0) { set_err(v, "no readable sparing table"); return -1; }
	qsort(sp, nsp, sizeof(udf_spare), spare_cmp);
	v->spare_plen = plen;
	v->n_spare = nsp;
	v->spare = sp;
	return 0;
}

void udf_unmount(udf_vol *v)
{
	free(v->spare);
	v->spare = NULL;
	v->n_spare = 0;
}

int udf_mount(udf_vol *v, udf_read_fn rd, void *ctx, uint32_t total_sectors)
{
	memset(v, 0, sizeof(*v));
	v->rd = rd;
	v->ctx = ctx;
	v->total_sectors = total_sectors;

	uint8_t buf[UDF_BS];

	// Anchor Volume Descriptor Pointer: block 256, else the last block, else
	// last - 256 (UDF 2.2.3). The latter two need the volume size.
	uint32_t cand[3] = { 256, 0, 0 };
	int ncand = 1;
	if (total_sectors > 257) { cand[1] = total_sectors - 1; cand[2] = total_sectors - 257; ncand = 3; }
	int found = 0;
	for (int i = 0; i < ncand && !found; i++)
		if (!v->rd(ctx, cand[i], 1, buf) && tag_id(buf) == TAG_AVDP) found = 1;
	if (!found) { set_err(v, "no UDF anchor"); return 0; }

	uint32_t mlen = le32(buf + 16), mloc = le32(buf + 20);
	uint32_t rlen = le32(buf + 24), rloc = le32(buf + 28);

	static uint8_t pd[UDF_BS], lvd[UDF_BS];
	if (!scan_vds(v, mloc, mlen, pd, lvd) && !scan_vds(v, rloc, rlen, pd, lvd))
	{
		set_err(v, "no partition / logical volume descriptor");
		return -1;
	}

	uint32_t bs = le32(lvd + 212);
	if (bs != UDF_BS) { set_err(v, "logical block size %u (need 2048)", bs); return -1; }

	uint16_t pd_num = le16(pd + 22);
	v->part_start = le32(pd + 188);
	v->part_len   = le32(pd + 192);

	uint32_t mtl   = le32(lvd + 264);
	uint32_t nmaps = le32(lvd + 268);
	if (mtl > UDF_BS - 440) { set_err(v, "partition map table too long (%u)", mtl); return -1; }

	const uint8_t *map = lvd + 440, *end = lvd + 440 + mtl;
	int pmap = -1;
	const uint8_t *sparable = NULL;
	for (uint32_t i = 0; i < nmaps && map + 2 <= end; i++)
	{
		uint8_t type = map[0], len = map[1];
		if (len < 2 || map + len > end) { set_err(v, "malformed partition map %u", i); return -1; }
		int spar = type == 2 && len >= 64 && is_sparable(map);
		if (type == 2 && !spar) { set_err(v, "%s", type2_reason(map)); return -1; }
		if (type == 1 || spar)
		{
			if (pmap >= 0) { set_err(v, "more than one partition map"); return -1; }
			uint16_t pnum = le16(map + (spar ? 38 : 4));
			if (pnum != pd_num)
			{
				set_err(v, "partition map refers to partition %u, descriptor is %u", pnum, pd_num);
				return -1;
			}
			pmap = (int)i;
			if (spar) sparable = map;
		}
		map += len;
	}
	if (pmap < 0) { set_err(v, "no type-1 partition map"); return -1; }
	v->part_ref = (uint16_t)pmap;
	if (sparable && load_sparing(v, sparable)) return -1;

	// File Set Descriptor: a long_ad in the LVD's contents-use field.
	const uint8_t *fsd_ad = lvd + 248;
	if (le16(fsd_ad + 8) != v->part_ref) { set_err(v, "file set descriptor in another partition"); udf_unmount(v); return -1; }
	if (read_part(v, le32(fsd_ad + 4), buf)) { udf_unmount(v); return -1; }
	if (tag_id(buf) != TAG_FSD) { set_err(v, "no file set descriptor"); udf_unmount(v); return -1; }
	memcpy(v->root_icb, buf + 400, 16);
	return 1;
}

// ---------------------------------------------------------------------------
// Files
// ---------------------------------------------------------------------------

void udf_file_free(udf_file *f)
{
	free(f->ext);
	free(f->inline_data);
	memset(f, 0, sizeof(*f));
}

static int push_run(udf_vol *v, udf_file *f, uint32_t *cap, uint64_t *cur,
                    uint32_t lba, uint32_t count, int recorded)
{
	if (f->n_ext == *cap)
	{
		uint32_t nc = *cap ? *cap * 2 : 16;
		udf_extent *ne = (udf_extent *)realloc(f->ext, nc * sizeof(udf_extent));
		if (!ne) { set_err(v, "out of memory"); return -1; }
		f->ext = ne;
		*cap = nc;
	}
	udf_extent *e = &f->ext[f->n_ext++];
	e->file_sector = *cur;
	e->lba         = lba;
	e->count       = count;
	e->recorded    = (uint8_t)recorded;
	*cur += count;
	return 0;
}

// One allocation descriptor's extent. A recorded extent that crosses a remapped
// (spared) packet is split, so each udf_extent stays contiguous on the disc.
static int push_ext(udf_vol *v, udf_file *f, uint32_t *cap, uint64_t *cur,
                    uint32_t bytes, uint32_t pos, int recorded)
{
	uint32_t count = (bytes + UDF_BS - 1) / UDF_BS;
	if (!recorded) return push_run(v, f, cap, cur, 0, count, 0);
	if ((uint64_t)pos + count > v->part_len)
	{
		set_err(v, "extent %u+%u outside the partition", pos, count);
		return -1;
	}
	while (count)
	{
		uint32_t run, lba = part_abs(v, pos, &run);
		uint32_t n = count < run ? count : run;
		if (push_run(v, f, cap, cur, lba, n, 1)) return -1;
		pos += n;
		count -= n;
	}
	return 0;
}

// Parse a run of allocation descriptors of `adtype` (0 = short, 1 = long).
// A type-3 descriptor continues the list in an Allocation Extent Descriptor.
static int parse_ads(udf_vol *v, udf_file *f, const uint8_t *p, uint32_t l_ad, int adtype,
                     uint32_t *cap, uint64_t *cur, int depth)
{
	uint32_t step = adtype ? 16 : 8;
	for (uint32_t o = 0; o + step <= l_ad; o += step)
	{
		uint32_t raw   = le32(p + o);
		uint32_t bytes = raw & 0x3FFFFFFF;
		uint32_t type  = raw >> 30;
		uint32_t pos   = le32(p + o + 4);
		if (!bytes) break;   // end of the list
		if (adtype && le16(p + o + 8) != v->part_ref)
		{
			set_err(v, "allocation descriptor in partition %u", le16(p + o + 8));
			return -1;
		}

		if (type == 3)
		{
			if (depth >= UDF_MAX_AED) { set_err(v, "too many allocation-extent continuations"); return -1; }
			uint8_t aed[UDF_BS];
			if (read_part(v, pos, aed)) return -1;
			if (tag_id(aed) != TAG_AED) { set_err(v, "bad allocation extent descriptor at %u", pos); return -1; }
			uint32_t nl = le32(aed + 20);
			if (nl > UDF_BS - 24) { set_err(v, "allocation extent descriptor too long"); return -1; }
			// The continuation REPLACES the rest of this list.
			return parse_ads(v, f, aed + 24, nl, adtype, cap, cur, depth + 1);
		}
		if (push_ext(v, f, cap, cur, bytes, pos, type == 0)) return -1;
	}
	return 0;
}

// Load the (Extended) File Entry named by a long_ad.
static int load_icb(udf_vol *v, const uint8_t *ad, udf_file *f)
{
	memset(f, 0, sizeof(*f));
	if (le16(ad + 8) != v->part_ref) { set_err(v, "ICB in partition %u", le16(ad + 8)); return -1; }

	uint8_t buf[UDF_BS];
	if (read_part(v, le32(ad + 4), buf)) return -1;

	int id = tag_id(buf);
	uint32_t l_ea, l_ad, base;
	if (id == TAG_FE)       { l_ea = le32(buf + 168); l_ad = le32(buf + 172); base = 176; }
	else if (id == TAG_EFE) { l_ea = le32(buf + 208); l_ad = le32(buf + 212); base = 216; }
	else { set_err(v, "not a file entry (tag %d) at block %u", id, le32(ad + 4)); return -1; }

	if ((uint64_t)base + l_ea + l_ad > UDF_BS) { set_err(v, "file entry overruns its block"); return -1; }

	uint16_t strategy = le16(buf + 20);
	if (strategy != 4) { set_err(v, "ICB strategy %u is not supported", strategy); return -1; }

	f->is_dir = (buf[27] == 4);
	f->size   = le64(buf + 56);

	const uint8_t *p = buf + base + l_ea;
	int adtype = le16(buf + 34) & 7;
	if (adtype == 3)
	{
		// The data lives inside the entry itself.
		if (f->size > l_ad) { set_err(v, "embedded file larger than its entry"); return -1; }
		f->inline_data = (uint8_t *)malloc(l_ad ? l_ad : 1);
		if (!f->inline_data) { set_err(v, "out of memory"); return -1; }
		memcpy(f->inline_data, p, l_ad);
		return 0;
	}
	if (adtype > 1) { set_err(v, "allocation descriptor type %d is not supported", adtype); return -1; }

	uint32_t cap = 0;
	uint64_t cur = 0;
	if (parse_ads(v, f, p, l_ad, adtype, &cap, &cur, 0)) { udf_file_free(f); return -1; }
	return 0;
}

int udf_file_map(const udf_file *f, uint64_t sector, uint32_t *lba, uint32_t *run)
{
	// Binary search: extents are in file order by construction.
	uint32_t lo = 0, hi = f->n_ext;
	while (lo < hi)
	{
		uint32_t mid = (lo + hi) / 2;
		const udf_extent *e = &f->ext[mid];
		if (sector < e->file_sector) hi = mid;
		else if (sector >= e->file_sector + e->count) lo = mid + 1;
		else
		{
			uint32_t off = (uint32_t)(sector - e->file_sector);
			*run = e->count - off;
			if (!e->recorded) { *lba = 0; return 0; }
			*lba = e->lba + off;
			return 1;
		}
	}
	*lba = 0;
	*run = 0;   // past the last extent
	return 0;
}

int udf_file_read(udf_vol *v, const udf_file *f, uint64_t sector, uint32_t count, uint8_t *buf)
{
	while (count)
	{
		if (f->inline_data)
		{
			uint64_t off = sector * UDF_BS;
			memset(buf, 0, UDF_BS);
			if (off < f->size)
			{
				uint64_t n = f->size - off;
				memcpy(buf, f->inline_data + off, n > UDF_BS ? UDF_BS : (size_t)n);
			}
			buf += UDF_BS; sector++; count--;
			continue;
		}

		uint32_t lba, run;
		int rec = udf_file_map(f, sector, &lba, &run);
		if (!run) { memset(buf, 0, (size_t)count * UDF_BS); return 0; }   // past the end
		if (run > count) run = count;
		if (rec)
		{
			if (v->rd(v->ctx, lba, run, buf)) { set_err(v, "read error at LBA %u", lba); return -1; }
		}
		else memset(buf, 0, (size_t)run * UDF_BS);
		buf += (size_t)run * UDF_BS;
		sector += run;
		count -= run;
	}
	return 0;
}

// ---------------------------------------------------------------------------
// Directories
// ---------------------------------------------------------------------------

// Compare a CS0 d-string name (compression id 8 = one byte per char, 16 = UCS-2
// big-endian) with an ASCII component, case-insensitively.
static int name_eq(const uint8_t *n, uint32_t len, const char *want, size_t wlen)
{
	if (len < 1) return 0;
	char tmp[256];
	size_t k = 0;
	if (n[0] == 8)
	{
		for (uint32_t i = 1; i < len && k < sizeof(tmp) - 1; i++) tmp[k++] = (char)n[i];
	}
	else if (n[0] == 16)
	{
		for (uint32_t i = 1; i + 1 < len && k < sizeof(tmp) - 1; i += 2)
			tmp[k++] = n[i] ? '?' : (char)n[i + 1];
	}
	else return 0;
	return k == wlen && !strncasecmp(tmp, want, wlen);
}

// Find `name` in a directory. Returns 1 and copies the entry's ICB long_ad, 0 if
// absent, -1 on error.
static int dir_find(udf_vol *v, const udf_file *dir, const char *name, size_t nlen,
                    uint8_t *icb, int *is_dir)
{
	if (dir->size > UDF_MAX_DIR) { set_err(v, "directory too large"); return -1; }
	uint32_t nsec = (uint32_t)((dir->size + UDF_BS - 1) / UDF_BS);
	uint8_t *data = (uint8_t *)malloc((size_t)(nsec ? nsec : 1) * UDF_BS);
	if (!data) { set_err(v, "out of memory"); return -1; }
	if (udf_file_read(v, dir, 0, nsec, data)) { free(data); return -1; }

	int ret = 0;
	uint64_t p = 0;
	while (p + 38 <= dir->size)
	{
		const uint8_t *fid = data + p;
		if (tag_id(fid) != TAG_FID) { set_err(v, "bad file identifier in a directory"); ret = -1; break; }
		uint8_t  ch  = fid[18];
		uint8_t  lfi = fid[19];
		uint16_t liu = le16(fid + 36);
		uint64_t rec = 4 * ((38 + (uint64_t)lfi + liu + 3) / 4);
		if (p + 38 + liu + lfi > dir->size) { set_err(v, "file identifier overruns its directory"); ret = -1; break; }

		// 0x08 = parent, 0x04 = deleted. A deleted entry keeps its name, and a
		// re-recorded file can leave one behind with the name we are looking for.
		if (!(ch & 0x0C) && name_eq(fid + 38 + liu, lfi, name, nlen))
		{
			memcpy(icb, fid + 20, 16);
			*is_dir = (ch & 0x02) != 0;
			ret = 1;
			break;
		}
		p += rec;
	}
	free(data);
	return ret;
}

int udf_lookup(udf_vol *v, const char *path, udf_file *out)
{
	memset(out, 0, sizeof(*out));
	uint8_t icb[16];
	memcpy(icb, v->root_icb, 16);

	const char *s = path;
	for (int depth = 0; depth < UDF_MAX_DEPTH; depth++)
	{
		while (*s == '/') s++;
		const char *e = strchr(s, '/');
		size_t len = e ? (size_t)(e - s) : strlen(s);

		udf_file dir;
		if (load_icb(v, icb, &dir)) return -1;
		if (!dir.is_dir) { udf_file_free(&dir); set_err(v, "not a directory"); return -1; }

		int is_dir = 0;
		int r = dir_find(v, &dir, s, len, icb, &is_dir);
		udf_file_free(&dir);
		if (r <= 0) return r;

		if (!e || !e[1]) return load_icb(v, icb, out) ? -1 : 1;
		if (!is_dir) return 0;
		s = e + 1;
	}
	set_err(v, "path too deep");
	return -1;
}

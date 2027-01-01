// dvd_cdinfo.cpp — see dvd_cdinfo.h.

#include <stdio.h>
#include <stdarg.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <ctype.h>
#include <errno.h>
#include <fcntl.h>
#include <unistd.h>
#include <time.h>
#include <sched.h>
#include <signal.h>
#include <sys/resource.h>
#include <sys/wait.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <scsi/sg.h>

#include "dvd_cdinfo.h"
#include "dvd_readahead.h"
#include "../../user_io.h"
#include "../../file_io.h"   // getRootDir()

#define CDINFO_LOG_PATH "/tmp/dvd_cdinfo.log"
#define CDINFO_DIR      "games/DVD/cdinfo"
#define LOOKUP_SCRIPT   "Scripts/cd_lookup.py"
#define LOOKUP_LOG_PATH "/tmp/dvd_cdlookup.log"
#define LOOKUP_OPT      "[86]"              // the OSD's CD Lookup (dvd/emu.sv)
// A drive took 6.4 s to say a disc has none (1.3 s with the head near the lead-in), so this
// is no command for the poll thread, nor one to cut short: the kernel resets a drive that
// times out. It runs on the read-ahead's worker once twice the limit is buffered.
#define CDTEXT_TIMEOUT_MS 15000
#define CDTEXT_AHEAD      (30u * 75u * 2352u / 2048u)      // 30 s of CD audio, in ring sectors
#define CDTEXT_MAX      (4 + 2048 * 18)     // 8 blocks of 256 packs: the format's most

static void info_log(const char *fmt, ...)
{
	char buf[384];
	va_list ap;
	va_start(ap, fmt);
	vsnprintf(buf, sizeof(buf), fmt, ap);
	va_end(ap);
	printf("DVD_CDINFO: %s\n", buf);
	FILE *f = fopen(CDINFO_LOG_PATH, "a");
	if (f) { fprintf(f, "%s\n", buf); fclose(f); }
}

// ============================================================== characters

// U+00A0..U+017F (Latin-1 Supplement, Latin Extended-A) in ASCII.
static const char *const latin_ascii[0x180 - 0xA0] = {
	" ","!","c","L","$","Y","|","S","\"","(c)","a","\"","-","","(r)","-",
	"o","+/-","2","3","'","u","P",".",",","1","o","\"","1/4","1/2","3/4","?",
	"A","A","A","A","A","A","AE","C","E","E","E","E","I","I","I","I",
	"D","N","O","O","O","O","O","x","O","U","U","U","U","Y","Th","ss",
	"a","a","a","a","a","a","ae","c","e","e","e","e","i","i","i","i",
	"d","n","o","o","o","o","o","/","o","u","u","u","u","y","th","y",
	"A","a","A","a","A","a","C","c","C","c","C","c","C","c","D","d",
	"D","d","E","e","E","e","E","e","E","e","E","e","G","g","G","g",
	"G","g","G","g","H","h","H","h","I","i","I","i","I","i","I","i",
	"I","i","IJ","ij","J","j","K","k","k","L","l","L","l","L","l","L",
	"l","L","l","N","n","N","n","N","n","'n","N","n","O","o","O","o",
	"O","o","OE","oe","R","r","R","r","R","r","S","s","S","s","S","s",
	"S","s","T","t","T","t","T","t","U","u","U","u","U","u","U","u",
	"U","u","U","u","W","w","Y","y","Y","Z","z","Z","z","Z","z","s",
};

static const char *cp_ascii(uint32_t c, char one[2])
{
	if (c == '\t') return " ";
	if (c < 0x20 || (c >= 0x7F && c < 0xA0)) return "";
	if (c < 0x7F) { one[0] = (char)c; one[1] = 0; return one; }
	if (c < 0x180) return latin_ascii[c - 0xA0];
	if (c >= 0x300 && c < 0x370) return "";              // combining marks: a decomposed accent
	switch (c)
	{
	case 0x2010: case 0x2011: case 0x2012: case 0x2013: case 0x2014: case 0x2015: case 0x2212:
		return "-";
	case 0x2018: case 0x2019: case 0x201A: case 0x201B: case 0x2032: case 0x2BC: return "'";
	case 0x201C: case 0x201D: case 0x201E: case 0x201F: case 0x2033: return "\"";
	case 0x2022: case 0x2024: return ".";
	case 0x2026: return "...";
	case 0x2044: case 0x2215: return "/";
	case 0x20AC: return "E";
	case 0x2122: return "(tm)";
	case 0x0218: return "S"; case 0x0219: return "s";    // Romanian comma-below
	case 0x021A: return "T"; case 0x021B: return "t";
	case 0x2002: case 0x2003: case 0x2009: case 0x202F: case 0x3000: return " ";
	case 0x200B: case 0x200E: case 0x200F: case 0xFEFF: return "";
	}
	// Full-width ASCII, common in text from Japanese discs
	if (c >= 0xFF01 && c <= 0xFF5E) { one[0] = (char)(c - 0xFEE0); one[1] = 0; return one; }
	return "?";
}

// One UTF-8 character of `s`, or 0 bytes if it is not valid UTF-8 there.
static int utf8_next(const uint8_t *s, uint32_t *c)
{
	if (s[0] < 0x80) { *c = s[0]; return 1; }
	int n = (s[0] & 0xE0) == 0xC0 ? 2 : (s[0] & 0xF0) == 0xE0 ? 3 : (s[0] & 0xF8) == 0xF0 ? 4 : 0;
	if (!n) return 0;
	uint32_t v = s[0] & (0x7F >> n);
	for (int i = 1; i < n; i++)
	{
		if ((s[i] & 0xC0) != 0x80) return 0;             // a NUL stops it here too
		v = v << 6 | (s[i] & 0x3F);
	}
	static const uint32_t least[5] = { 0, 0, 0x80, 0x800, 0x10000 };
	if (v < least[n]) return 0;                          // overlong
	*c = v;
	return n;
}

void dvd_cdinfo_ascii(const char *in, int latin1, char *out, size_t n)
{
	if (!n) return;
	const uint8_t *s = (const uint8_t *)in;
	if (!latin1)
		for (const uint8_t *p = s; *p; )
		{
			uint32_t c;
			int k = utf8_next(p, &c);
			if (!k) { latin1 = 1; break; }
			p += k;
		}

	size_t o = 0;
	int lost = 0, seen = 0, blank = 1;                   // blank: eat leading and double spaces
	while (*s && o < n - 1)
	{
		uint32_t c;
		char one[2];
		if (latin1) c = *s++;
		else s += utf8_next(s, &c);
		const char *a = cp_ascii(c, one);
		if (c >= 0x180 && a[0] == '?') lost++;
		for (; *a && o < n - 1; a++)
		{
			if (*a == ' ') { if (blank) continue; blank = 1; }
			else { blank = 0; seen++; }
			out[o++] = *a;
		}
	}
	while (o && out[o - 1] == ' ') o--;
	if (lost * 2 > seen) o = 0;
	out[o] = 0;
}

int dvd_cdinfo_any(const dvd_cdinfo_text *t)
{
	int n = 0;
	for (int i = 0; i <= DVD_CDINFO_TRACKS; i++) n += !!t->title[i][0] + !!t->artist[i][0];
	return n;
}

// ================================================================= CD-Text
//
// Red Book lead-in packs (MMC READ TOC format 5): 18 bytes each,
//   [0] type (0x80 title, 0x81 performer, 0x8F sizes)  [1] track, 0 = the album
//   [2] sequence  [3] b7 double-byte, b6:4 language block, b3:0 characters of this
//   string already sent  [4..15] text  [16..17] CRC-16/CCITT, inverted
// A string runs across packs and ends in NUL; the next one starts right behind it and
// belongs to the next track. "\t" alone repeats the previous track's.

static uint16_t cdtext_crc(const uint8_t *p, int n)
{
	uint16_t c = 0;
	while (n--)
	{
		c ^= (uint16_t)(*p++ << 8);
		for (int b = 0; b < 8; b++) c = (uint16_t)(c & 0x8000 ? c << 1 ^ 0x1021 : c << 1);
	}
	return (uint16_t)~c;
}

static int cdtext_pack_ok(const uint8_t *p)
{
	uint16_t got = (uint16_t)(p[16] << 8 | p[17]);
	// Some drives check the CRC themselves and hand back zeros in its place.
	return !got || got == cdtext_crc(p, 16);
}

int dvd_cdinfo_parse_cdtext(const uint8_t *buf, size_t len, dvd_cdinfo_text *out,
                            char *why, int whysz)
{
	memset(out, 0, sizeof(*out));
	if (why && whysz) why[0] = 0;
	size_t want = len >= 2 ? (size_t)(buf[0] << 8 | buf[1]) + 2 : 0;
	if (want < len) len = want;
	int npack = len > 4 ? (int)((len - 4) / 18) : 0;
	const uint8_t *pk = buf + 4;
	if (!npack) { snprintf(why, whysz, "no CD-Text on this disc"); return 0; }

	// Each block's character set and language, from its three size packs: the first
	// holds the character set, the last the eight blocks' language codes.
	int have[8] = { 0 }, charset[8] = { 0 }, lang[8] = { 0 }, bad = 0;
	for (int i = 0; i < npack; i++)
	{
		const uint8_t *p = pk + i * 18;
		if (!cdtext_pack_ok(p)) { bad++; continue; }
		int b = (p[3] >> 4) & 7;
		if (p[0] == 0x80 || p[0] == 0x81)
		{
			have[b] = 1;
			if (p[3] & 0x80) charset[b] = 0x80;
		}
		if (p[0] == 0x8F && p[1] == 0 && p[4]) charset[b] = p[4];
		if (p[0] == 0x8F && p[1] == 2)
			for (int k = 0; k < 8; k++) if (p[8 + k]) lang[k] = p[8 + k];
	}
	int blk = -1, skipped = 0;
	for (int b = 0; b < 8; b++)
	{
		if (!have[b]) continue;
		if (charset[b] > 1) { skipped = charset[b]; continue; }    // 0 ISO-8859-1, 1 ASCII
		if (blk < 0 || (lang[b] == 0x09 && lang[blk] != 0x09)) blk = b;
	}
	if (blk < 0)
	{
		if (skipped) snprintf(why, whysz, "only in character set 0x%02X, which cannot be shown", skipped);
		else snprintf(why, whysz, "%d of %d packs bad, none usable", bad, npack);
		return 0;
	}

	for (int type = 0x80; type <= 0x81; type++)
	{
		char (*dst)[DVD_CDINFO_STR] = type == 0x80 ? out->title : out->artist;
		char cur[DVD_CDINFO_STR * 2];
		int n = 0, track = -1, next_seq = -1, lost = 0;
		for (int i = 0; i < npack; i++)
		{
			const uint8_t *p = pk + i * 18;
			if (p[0] != type || ((p[3] >> 4) & 7) != blk || !cdtext_pack_ok(p)) continue;
			int k = 4;
			if (track < 0 || p[2] != next_seq)
			{
				// The start, or a pack was lost: what is left of a string whose head is
				// missing is skipped, and this pack names the track it was for.
				track = p[1] & 0x7F;
				n = 0;
				lost = (p[3] & 15) != 0;
			}
			next_seq = (p[2] + 1) & 0xFF;
			for (; k < 16; k++)
			{
				if (p[k] && lost) continue;
				if (!p[k] && lost) { lost = 0; track++; continue; }
				if (p[k]) { if (n < (int)sizeof(cur) - 1) cur[n++] = (char)p[k]; continue; }
				cur[n] = 0;
				n = 0;
				if (track > DVD_CDINFO_TRACKS) break;
				if (!strcmp(cur, "\t") && track > 0)
					memcpy(dst[track], dst[track - 1], DVD_CDINFO_STR);
				else dvd_cdinfo_ascii(cur, 1, dst[track], DVD_CDINFO_STR);
				track++;
			}
		}
	}
	int found = dvd_cdinfo_any(out);
	if (!found) snprintf(why, whysz, "the CD-Text is empty");
	else if (bad) snprintf(why, whysz, "%d of %d packs bad", bad, npack);
	return found;
}

// READ TOC/PMA/ATIP, format 5. The length first: a drive may answer a request longer
// than its data with an error instead of a short transfer.
static int cdtext_cmd(int fd, uint8_t *dst, int len, int *sense)
{
	uint8_t cdb[10] = { 0x43, 0, 5, 0, 0, 0, 0, (uint8_t)(len >> 8), (uint8_t)len, 0 };
	uint8_t sb[32] = { 0 };
	struct sg_io_hdr io;
	memset(&io, 0, sizeof(io));
	io.interface_id = 'S';
	io.cmdp = cdb; io.cmd_len = sizeof(cdb);
	io.dxferp = dst; io.dxfer_len = (unsigned)len;
	io.dxfer_direction = SG_DXFER_FROM_DEV;
	io.sbp = sb; io.mx_sb_len = sizeof(sb);
	io.timeout = CDTEXT_TIMEOUT_MS;
	*sense = -1;
	if (ioctl(fd, SG_IO, &io) < 0) return -1;
	if ((io.info & SG_INFO_OK_MASK) != SG_INFO_OK)
	{
		*sense = (sb[0] & 0x7E) == 0x72 ? (sb[1] & 15) << 8 | sb[2] : (sb[2] & 15) << 8 | sb[12];
		return -1;
	}
	return len - io.resid;
}

static int read_cdtext(int fd, dvd_cdinfo_text *out)
{
	uint8_t hdr[4];
	char why[120];
	int sense;
	if (cdtext_cmd(fd, hdr, 4, &sense) < 4)
	{
		info_log("the drive gave no CD-Text (sense %X)", sense);
		return 0;
	}
	int len = (hdr[0] << 8 | hdr[1]) + 2;
	if (len > CDTEXT_MAX) { info_log("CD-Text of %d bytes, cut at %d", len, CDTEXT_MAX); len = CDTEXT_MAX; }
	if (len <= 4) { info_log("no CD-Text on this disc"); return 0; }
	uint8_t *buf = (uint8_t *)malloc((size_t)len);
	if (!buf) return 0;
	int got = cdtext_cmd(fd, buf, len, &sense), n = 0;
	if (got < 4) info_log("reading %d bytes of CD-Text failed (sense %X)", len, sense);
	else
	{
		n = dvd_cdinfo_parse_cdtext(buf, (size_t)got, out, why, sizeof(why));
		info_log("CD-Text: %d string(s) in %d bytes%s%s", n, got, why[0] ? ": " : "", why);
	}
	free(buf);
	return n;
}

// ================================================================ the file

int dvd_cdinfo_parse_file(const char *text, size_t len, dvd_cdinfo_text *out)
{
	memset(out, 0, sizeof(*out));
	size_t i = len >= 3 && !memcmp(text, "\xEF\xBB\xBF", 3) ? 3 : 0;
	while (i < len)
	{
		char line[512];
		size_t n = 0;
		for (; i < len && text[i] != '\n'; i++)
			if (text[i] != '\r' && n < sizeof(line) - 1) line[n++] = text[i];
		i++;
		line[n] = 0;
		char *k = line;
		while (isspace((unsigned char)*k)) k++;
		char *v = strchr(k, '=');
		if (*k == '#' || !v) continue;
		*v++ = 0;
		for (char *e = k + strlen(k); e > k && isspace((unsigned char)e[-1]); ) *--e = 0;

		int t = 0;
		char *dot = strchr(k, '.');
		if (dot)
		{
			char *end;
			t = (int)strtol(k, &end, 10);
			if (end != dot || t < 1 || t > DVD_CDINFO_TRACKS) continue;
			k = dot + 1;
		}
		char *dst = !strcasecmp(k, "artist") ? out->artist[t]
		          : !strcasecmp(k, dot ? "title" : "album") ? out->title[t] : 0;
		if (dst) dvd_cdinfo_ascii(v, 0, dst, DVD_CDINFO_STR);
	}
	return dvd_cdinfo_any(out);
}

static void file_path(const char *id, char *out, size_t n)
{
	snprintf(out, n, "%s/%s/%s.txt", getRootDir(), CDINFO_DIR, id);
}

static int read_file(const char *id, dvd_cdinfo_text *out)
{
	char path[1024];
	file_path(id, path, sizeof(path));
	int fd = open(path, O_RDONLY | O_CLOEXEC);
	if (fd < 0) return 0;
	static char buf[64 * 1024];          // 199 strings of 160 bytes and their keys: ~35 KB
	ssize_t got = read(fd, buf, sizeof(buf));
	close(fd);
	int n = got > 0 ? dvd_cdinfo_parse_file(buf, (size_t)got, out) : 0;
	info_log("%s: %d string(s)%s", path, n, got == (ssize_t)sizeof(buf) ? " (the file is too long: cut)" : "");
	return n;
}

// ============================================================== the disc ID
//
// https://musicbrainz.org/doc/Disc_ID_Calculation: SHA-1 over the upper-case hex of the
// first and last track numbers, the lead-out and 99 track offsets, base64 with + / =
// written . _ -

static void sha1(const uint8_t *msg, size_t len, uint8_t out[20])
{
	uint32_t h[5] = { 0x67452301, 0xEFCDAB89, 0x98BADCFE, 0x10325476, 0xC3D2E1F0 };
	size_t total = (len + 8) / 64 * 64 + 64;
	for (size_t off = 0; off < total; off += 64)
	{
		uint8_t b[64];
		for (size_t i = 0; i < 64; i++)
		{
			size_t p = off + i;
			b[i] = p < len ? msg[p] : p == len ? 0x80
			     : p >= total - 8 ? (uint8_t)((uint64_t)len * 8 >> (8 * (total - 1 - p))) : 0;
		}
		uint32_t w[80];
		for (int i = 0; i < 16; i++)
			w[i] = (uint32_t)b[i * 4] << 24 | b[i * 4 + 1] << 16 | b[i * 4 + 2] << 8 | b[i * 4 + 3];
#define ROL(x, n) ((x) << (n) | (x) >> (32 - (n)))
		for (int i = 16; i < 80; i++) w[i] = ROL(w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16], 1);
		uint32_t a = h[0], c1 = h[1], c = h[2], d = h[3], e = h[4];
		for (int i = 0; i < 80; i++)
		{
			uint32_t f = i < 20 ? (c1 & c) | (~c1 & d) : i < 40 ? c1 ^ c ^ d
			           : i < 60 ? (c1 & c) | (c1 & d) | (c & d) : c1 ^ c ^ d;
			static const uint32_t k[4] = { 0x5A827999, 0x6ED9EBA1, 0x8F1BBCDC, 0xCA62C1D6 };
			uint32_t t = ROL(a, 5) + f + e + k[i / 20] + w[i];
			e = d; d = c; c = ROL(c1, 30); c1 = a; a = t;
		}
#undef ROL
		h[0] += a; h[1] += c1; h[2] += c; h[3] += d; h[4] += e;
	}
	for (int i = 0; i < 20; i++) out[i] = (uint8_t)(h[i / 4] >> (24 - 8 * (i % 4)));
}

// The part of the disc the ID covers. On an enhanced CD (data AFTER the audio) it is the
// audio session alone, whose lead-out is 11,400 sectors before the data track: that
// session's lead-out (6,750) plus the next one's lead-in (4,500) and pregap (150).
static int id_span(const dvd_cdinfo_toc *t, int *last, int *leadout)
{
	*last = t->last; *leadout = t->leadout;
	if (t->first < 1 || t->last > DVD_CDINFO_TRACKS || t->first > t->last) return -1;
	while (*last > t->first && t->data[*last]) { *leadout = t->lba[*last] - 11400; (*last)--; }
	if (t->data[*last] || *leadout <= t->lba[*last]) return -1;
	return 0;
}

int dvd_cdinfo_disc_id(const dvd_cdinfo_toc *t, char id[29])
{
	int last, leadout;
	id[0] = 0;
	if (id_span(t, &last, &leadout)) return -1;
	char s[4 + 100 * 8 + 1];
	int n = sprintf(s, "%02X%02X%08X", t->first, last, leadout + 150);
	for (int i = 1; i <= 99; i++)
		n += sprintf(s + n, "%08X", i >= t->first && i <= last ? t->lba[i] + 150 : 0);
	uint8_t h[21] = { 0 };
	sha1((const uint8_t *)s, (size_t)n, h);
	static const char b64[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._";
	for (int i = 0; i < 7; i++)
	{
		uint32_t v = (uint32_t)h[i * 3] << 16 | h[i * 3 + 1] << 8 | h[i * 3 + 2];
		for (int k = 0; k < 4; k++) id[i * 4 + k] = b64[v >> (18 - 6 * k) & 63];
	}
	id[27] = '-';                        // 20 bytes: the last group is two bytes long
	id[28] = 0;
	return 0;
}

// ================================================================= the blob

int dvd_cdinfo_encode(const dvd_cdinfo_text *t, const int *num, int n,
                      uint8_t *out, int cap, int *cut)
{
	const char *s[2 + 2 * DVD_CDINFO_TRACKS];
	*cut = 0;
	if (n < 1 || n > DVD_CDINFO_TRACKS || cap < 12 || !dvd_cdinfo_any(t)) return 0;
	if (cap > DVD_CDINFO_MAX_BLOB) cap = DVD_CDINFO_MAX_BLOB;
	cap -= cap % 6;
	int ns = 0;
	s[ns++] = t->title[0];
	s[ns++] = t->artist[0];
	for (int i = 0; i < n; i++)
	{
		if (num[i] < 1 || num[i] > DVD_CDINFO_TRACKS) return 0;
		s[ns++] = t->title[num[i]];
		const char *a = t->artist[num[i]];
		s[ns++] = strcmp(a, t->artist[0]) ? a : "";      // the core falls back to the album's
	}

	int keep = DVD_CDINFO_STR, size;
	for (;; keep--)
	{
		size = 8;
		for (int i = 0; i < ns; i++)
		{
			int l = (int)strlen(s[i]);
			size += (l > keep ? keep : l) + 1;
		}
		if (size <= cap) break;
		if (keep <= 4) return 0;
		*cut = keep - 1;
	}

	memcpy(out, "CDTX", 4);
	out[4] = 1;
	out[5] = (uint8_t)n;
	int o = 8;
	for (int i = 0; i < ns; i++)
	{
		int l = (int)strlen(s[i]), m = l > keep ? keep : l;
		for (int k = 0; k < m; k++)
		{
			char c = l > keep && k >= keep - 3 ? '.' : s[i][k];
			// the characters the glyph bank has no room for
			c = c == '[' ? '(' : c == ']' ? ')' : c == '\\' ? '/' : c == '^' ? '\'' : c == '_' ? ' '
			  : c == '@' ? 0x7F : c;
			out[o++] = (uint8_t)c;
		}
		out[o++] = 0;
	}
	while (o % 6) out[o++] = 0;
	out[6] = (uint8_t)o;
	out[7] = (uint8_t)(o >> 8);
	return o;
}

// ================================================================ the live side

static uint8_t g_blob[DVD_CDINFO_MAX_BLOB];
static int     g_len = 0, g_pending = 0;
static int     g_num[DVD_CDINFO_TRACKS], g_n = 0;
static char    g_id[29];
static dvd_cdinfo_toc g_disc;
static int     g_cdt_fd = -1;                   // the drive, CD-Text still to be asked for
static dvd_cdinfo_text g_cdt;               // the worker's answer, once g_cdt_done is 1
static int     g_cdt_done = 0;              // atomic: 1 = none, 2 = some
static int     g_cdt_asked = 0;
static int     g_want = 0;                  // no track is named and the disc has an ID: ask, once
static pid_t   g_child = -1;

static int has_titles(const dvd_cdinfo_text *t)
{
	for (int i = 1; i <= DVD_CDINFO_TRACKS; i++) if (t->title[i][0]) return 1;
	return 0;
}

static void queue_text(const dvd_cdinfo_text *t, const char *from)
{
	int cut;
	g_len = dvd_cdinfo_encode(t, g_num, g_n, g_blob, sizeof(g_blob), &cut);
	g_pending = g_len > 0;
	info_log("%s: \"%s\" by \"%s\", %d track(s), %d bytes", from, t->title[0], t->artist[0], g_n, g_len);
	if (cut) info_log("too much text for the core: strings cut to %d characters", cut);
}

void dvd_cdinfo_open(int fd, const dvd_cdinfo_toc *toc, const dvd_cdinfo_text *sheet,
                     const int *num, int n)
{
	static dvd_cdinfo_text t;            // 32 KB: off the stack
	int named = 0;
	dvd_cdinfo_close();
	if (n < 1 || n > DVD_CDINFO_TRACKS) return;
	memcpy(g_num, num, sizeof(g_num[0]) * (size_t)n);
	g_n = n;

	if (toc && !dvd_cdinfo_disc_id(toc, g_id)) { g_disc = *toc; info_log("disc ID %s", g_id); }
	else { g_id[0] = 0; info_log("no disc ID for this layout"); }

	if (g_id[0] && read_file(g_id, &t))  { named = 1; queue_text(&t, "file"); }   // the user's: no lookup
	else if (sheet && dvd_cdinfo_any(sheet)) { named = has_titles(sheet); queue_text(sheet, "cue sheet"); }
	else if (fd >= 0) { g_cdt_fd = fd; return; }              // cdtext_service() goes on from here
	g_want = !named && g_id[0];
}

// the read-ahead's thread
static void cdtext_job(void)
{
	__atomic_store_n(&g_cdt_done, read_cdtext(g_cdt_fd, &g_cdt) ? 2 : 1, __ATOMIC_SEQ_CST);
}

static void cdtext_service(void)
{
	if (!g_cdt_asked)
	{
		g_cdt_asked = 1;
		if (dvd_ra_active()) dvd_ra_job(cdtext_job, CDTEXT_AHEAD);
		else { info_log("no read-ahead: CD-Text not asked for"); g_cdt_done = 1; }
	}
	int got = __atomic_load_n(&g_cdt_done, __ATOMIC_SEQ_CST), named = 0;
	if (!got) return;
	if (got == 2) { named = has_titles(&g_cdt); queue_text(&g_cdt, "CD-Text"); }
	g_cdt_fd = -1;
	g_want = !named && g_id[0];
}

// ============================================================== the lookup
//
// tools/cd_lookup.py does it, in a child: user_io_poll() is the core's data pump and may
// not wait for a network. Opt-in (the OSD's CD Lookup), one question per disc inserted,
// and its answer arrives as the file read_file() reads.

static void lookup_start(void)
{
	char script[1024], out[1024], toc[32 + DVD_CDINFO_TRACKS * 8];
	int last, leadout;
	g_want = 0;
	snprintf(script, sizeof(script), "%s/%s", getRootDir(), LOOKUP_SCRIPT);
	if (access(script, R_OK)) { info_log("no lookup: %s is not there", script); return; }
	if (id_span(&g_disc, &last, &leadout)) return;
	file_path(g_id, out, sizeof(out));
	int n = snprintf(toc, sizeof(toc), "%d %d %d", g_disc.first, last, leadout + 150);
	for (int i = g_disc.first; i <= last; i++)
		n += snprintf(toc + n, sizeof(toc) - (size_t)n, " %d", g_disc.lba[i] + 150);

	pid_t p = fork();
	if (p < 0) { info_log("no lookup: fork failed (%d)", errno); return; }
	if (!p)
	{
		// Out of the player's way: off its core (Main is pinned to CPU 1) and niced; and
		// without its files, or the drive could not be ejected while this runs.
		cpu_set_t set;
		CPU_ZERO(&set);
		CPU_SET(0, &set);
		sched_setaffinity(0, sizeof(set), &set);
		setpriority(PRIO_PROCESS, 0, 19);
		int fd = open(LOOKUP_LOG_PATH, O_WRONLY | O_CREAT | O_TRUNC, 0644);
		if (fd >= 0) { dup2(fd, 1); dup2(fd, 2); }
		for (int i = 3; i < 1024; i++) close(i);
		execlp("python3", "python3", script, "--id", g_id, "--toc", toc, "--out", out, (char *)0);
		_exit(127);
	}
	g_child = p;
	info_log("looking up %s", g_id);
}

static void lookup_reap(void)
{
	int st = 0;
	pid_t r = waitpid(g_child, &st, WNOHANG);
	if (!r) return;
	g_child = -1;
	static dvd_cdinfo_text t;
	if (r < 0 || !WIFEXITED(st) || WEXITSTATUS(st) > 1)
		info_log("lookup failed (%s): see %s", r < 0 ? "lost" : WIFEXITED(st) ? "exit" : "signal", LOOKUP_LOG_PATH);
	else if (WEXITSTATUS(st) == 1) info_log("MusicBrainz does not know this disc");
	else if (read_file(g_id, &t)) queue_text(&t, "lookup");
}

void dvd_cdinfo_close(void)
{
	g_cdt_fd = -1;
	g_cdt_done = g_cdt_asked = 0;        // the worker is gone: dvd_ra_stop() came first
	g_pending = 0;
	g_len = 0;
	g_n = 0;
	g_id[0] = 0;
	g_want = 0;
	if (g_child > 0)
	{
		// The disc is gone, and so is the question. Killed, it is reaped at once.
		kill(g_child, SIGKILL);
		waitpid(g_child, 0, 0);
		g_child = -1;
	}
}

void dvd_cdinfo_service(void)
{
	if (g_cdt_fd >= 0) cdtext_service();
	if (g_child > 0) lookup_reap();
	else if (g_want && user_io_status_get(LOOKUP_OPT)) lookup_start();   // turned on mid-disc counts
	if (!g_pending) return;
	g_pending = 0;
	user_io_set_index(DVD_CDINFO_INDEX);
	user_io_set_download(1);
	user_io_file_tx_data(g_blob, (uint32_t)g_len);
	user_io_set_download(0);
}

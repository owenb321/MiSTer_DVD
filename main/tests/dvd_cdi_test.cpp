// dvd_cdi_test.cpp — physical CD-i Digital Video detection (issue #205).
//
// Field report: a Philips CD-i Digital Video disc (Top Gun) was "not DVD-Video,
// VCD/SVCD or an audio CD -- not mounting", while the White Book VCD of the same
// film played. dvd_vcd_probe() needs CD001 + MPEGAV/MPEG2; a CD-i disc carries a
// CD-i disc label at sector 16 instead. dvd_cdi_probe() accepts that label, but
// only with MPEG on the disc, so a CD-i GAME still does not auto-mount.
//
//   [1] a CD-i movie (label + MPEG from sector 5218, HFRO's layout) -> 1, named
//   [2] a CD-i game (label, no MPEG) -> 0
//   [3] MPEG at only one of the three sample points -> 1
//   [4] a pack start in a FORM 1 sector is not MPEG -> 0
//   [5] an ISO9660 PVD (a VCD, a data CD) is not a CD-i label -> 0
//   [6] the drive refuses READ CD (ILLEGAL REQUEST) -> 0, a verdict
//   [6b] the drive is NOT READY (busy) -> -1, no verdict: the caller retries
//   [6c] the label reads but no sample does -> -1
//   [7] the samples stay inside the span dvd_vcd_open() serves (a trailing CD-DA
//       track is not sampled), and the probe's reads are bounded
//   [8] a scratched sample sector is skipped, the next one in the run tried
//   [9] a CD-i game whose sample reads are refused is still a verdict (0)
//   [13] where the film starts: the first file opening with MPEG, from the CD-i
//        directory (HFRO: the intro at 4249, not the film at 5218), or the span's
//        first sector whenever that cannot be told
//
// Build with main/tests/run_tests.sh.

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <limits.h>
#include <sys/ioctl.h>
#include <linux/cdrom.h>
#include <scsi/sg.h>

static int errs = 0;
static void check(const char *what, long got, long want)
{
    if (got != want) { printf("  FAIL %-58s got %ld, want %ld\n", what, got, want); errs++; }
    else             { printf("  ok   %-58s %ld\n", what, got); }
}

// ------------------------------------------------------------------ fake disc
// Track 1 data from LBA 0; optionally a CD-DA track 2 after it; leadout at the end.
static const char *disc_sig = "CD-I ";  // sector 16's standard identifier
static int disc_len = 330000;           // the data span (HFRO is ~330,000 sectors)
static int disc_audio_after = 0;        // >0: a CD-DA track 2 of this many sectors
static int mpeg_lo = 5218, mpeg_hi = 330000;   // [lo, hi): Form 2 MPEG packs
static int mpeg_form1 = 0;              // the "MPEG" sectors claim Form 1 instead
static int readcd_ok = 1;               // 1 READ CD works, 0 REFUSED, -1 NOT READY
static int samples_fail = 0;            // every read but sector 16's: 0 fine, 2 REFUSED, -1 NOT READY
static int bad_lba = -1;                // one unreadable sector
static int bad2_lba = -1, bad2_seen = 0; // unreadable from its SECOND read on
static int zero_lo = -1, zero_hi = -1;  // [lo, hi): REALLY blank (a zero payload on disc)
static int stale16 = 0;                 // a read STARTING at 16 returns zeros (GOOD status);
                                        // 2: so does sector 16 in any read
static int blank0 = 0;                  // sector 0 reads GOOD with header only (zeros)
static int stuck = 0;                   // the rig's stuck drive: sectors near the START
                                        // (< 50000) read blank until a STOP+START UNIT;
                                        // far ones still read (MEASURED, 2026-12-13)
static int stuck_after_far = 0;         // ...and it gets stuck after a read past LBA 50000
static int respins = 0;
static int reads = 0, max_lba_read = -1;
// A CD-i file system (Green Book: a path table, ISO9660-style directory records), in
// HFRO disc 1's layout: the player program, then CDI/BUMPER.DAT (the intro, MPEG,
// 4249-5015), 202 sectors of Form 1 menu data, MPEGAV/MUSIC01.DAT (the film, 5218-).
#define FS_PT    20
#define FS_ROOT  21
#define FS_CDI   22
#define FS_MPEG  23
#define FS_BULK  30            // extra directories, FS_BULK + i
static int fs = 0;             // 1: the label points at a path table
static int fs_film_first = 0;  // MPEGAV listed in the path table before CDI
static int fs_bumper = 4249, fs_film = 5218;
static int intro_lo = 0, intro_hi = 0;   // [lo, hi): MPEG packs of the intro
static int fs_pt_size = 0;     // >0: the label claims this path table size
static int fs_dir_secs = 1;    // the CDI directory's size, in sectors, as it claims
static int fs_bulk_dirs = 0, fs_bulk_files = 50;   // extra directories of data files

static void be32(uint8_t *p, uint32_t v) { p[0] = v >> 24; p[1] = v >> 16; p[2] = v >> 8; p[3] = v; }
static int put_rec(uint8_t *u, int j, const char *name, int nl, int ext, uint32_t size)
{
    int len = 33 + nl + !(nl & 1);
    memset(u + j, 0, len);
    u[j] = len; be32(u + j + 6, ext); be32(u + j + 14, size); u[j + 32] = nl;
    memcpy(u + j + 33, name, nl);
    return j + len;
}
static int put_pt(uint8_t *u, int i, const char *name, int nl, int lba)
{
    u[i] = nl; u[i + 1] = 0; be32(u + i + 2, lba); u[i + 6] = 0; u[i + 7] = 1;
    memcpy(u + i + 8, name, nl);
    return i + 8 + nl + (nl & 1);
}
static int fs_pt(uint8_t *u)
{
    int i = put_pt(u, 0, "\0", 1, FS_ROOT);
    if (fs_film_first) i = put_pt(u, i, "MPEGAV", 6, FS_MPEG);
    i = put_pt(u, i, "CDI", 3, FS_CDI);
    if (!fs_film_first) i = put_pt(u, i, "MPEGAV", 6, FS_MPEG);
    for (int d = 0; d < fs_bulk_dirs; d++) { char n[8]; snprintf(n, sizeof(n), "B%03d", d); i = put_pt(u, i, n, 4, FS_BULK + d); }
    return i;
}
static void fs_sector(int lba, uint8_t *u)
{
    int j = 0;
    if (lba == FS_ROOT)
    {
        j = put_rec(u, j, "\0", 1, FS_ROOT, 2048);
        j = put_rec(u, j, "\1", 1, FS_ROOT, 2048);
        j = put_rec(u, j, "copyright", 9, 24, 2);
        j = put_rec(u, j, "CDI", 3, FS_CDI, 2048);
        j = put_rec(u, j, "MPEGAV", 6, FS_MPEG, 2048);
        j = put_rec(u, j, "path_tbl", 8, FS_PT, 36);
    }
    else if (lba == FS_CDI)
    {
        j = put_rec(u, j, "\0", 1, FS_CDI, 2048u * fs_dir_secs);
        j = put_rec(u, j, "\1", 1, FS_ROOT, 2048);
        j = put_rec(u, j, "CDI_FLM1.APP", 12, 25, 9980);
        j = put_rec(u, j, "ALL.RTF", 7, 26, 3938304);
        j = put_rec(u, j, "BUMPER.DAT", 10, fs_bumper, 1570816);
        j = put_rec(u, j, "NINTRO01.DAT", 12, 5016, 92160);
    }
    else if (lba == FS_MPEG)
    {
        j = put_rec(u, j, "\0", 1, FS_MPEG, 2048);
        j = put_rec(u, j, "\1", 1, FS_ROOT, 2048);
        j = put_rec(u, j, "MUSIC01.DAT", 11, fs_film, 580003840);
    }
    else if (lba >= FS_BULK && lba < FS_BULK + fs_bulk_dirs)
    {
        j = put_rec(u, j, "\0", 1, lba, 2048);
        j = put_rec(u, j, "\1", 1, FS_ROOT, 2048);
        for (int f = 0; f < fs_bulk_files; f++)
        {
            char n[8]; snprintf(n, sizeof(n), "F%03d", f);
            j = put_rec(u, j, n, 4, 1000 + (lba - FS_BULK) * 64 + f, 2048);
        }
    }
}

static void fill_sector(int lba, uint8_t *raw)
{
    memset(raw, 0, 2352);
    memset(raw + 1, 0xFF, 10);           // sync pattern
    raw[15] = 2;                         // Mode 2
    raw[18] = raw[22] = 0x08;            // submode: data, Form 1
    if (lba == 16)
    {
        uint8_t *u = raw + 24;
        u[0] = 1; memcpy(u + 1, disc_sig, 5); u[6] = 1;
        memset(u + 40, ' ', 32); memcpy(u + 40, "TOP_GUN", 7);
        if (fs) { be32(u + 136, fs_pt_size ? fs_pt_size : fs_pt(raw + 24 + 1024) ); memset(u + 1024, 0, 1024); be32(u + 148, FS_PT); }
        return;
    }
    if (fs && lba == FS_PT) { fs_pt(raw + 24); return; }
    if (fs && (lba == FS_ROOT || lba == FS_CDI || lba == FS_MPEG ||
               (lba >= FS_BULK && lba < FS_BULK + fs_bulk_dirs))) { fs_sector(lba, raw + 24); return; }
    if (lba >= intro_lo && lba < intro_hi)
    {
        raw[18] = raw[22] = 0x20 | 0x02;
        raw[24] = 0; raw[25] = 0; raw[26] = 1; raw[27] = 0xBA;
        return;
    }
    if (lba >= mpeg_lo && lba < mpeg_hi)
    {
        if (!mpeg_form1) raw[18] = raw[22] = 0x20 | 0x02;   // Form 2, video
        raw[24] = 0; raw[25] = 0; raw[26] = 1; raw[27] = 0xBA;
    }
}

#define ioctl(fd, req, arg) test_ioctl(fd, req, arg)
static int test_ioctl(int, unsigned long req, void *arg)
{
    if (req == SG_IO)
    {
        struct sg_io_hdr *io = (struct sg_io_hdr *)arg;
        uint8_t *cdb = (uint8_t *)io->cmdp;
        if (cdb[0] == 0x1B)                 // START STOP UNIT: the START cures it
        {
            if (io->dxfer_direction != SG_DXFER_NONE) return -1;
            if (cdb[4] & 1) { respins++; stuck = 0; }
            return 0;
        }
        if (cdb[0] != 0xBE) return -1;
        int k = cdb[8];
        if (cdb[9] != 0xF8 || k < 1 || io->dxfer_len != 2352u * k) return -1;
        int lba = (cdb[2] << 24) | (cdb[3] << 16) | (cdb[4] << 8) | cdb[5];
        int fail = readcd_ok != 1 ? readcd_ok : (lba != 16 && samples_fail) ? (samples_fail == 2 ? 0 : samples_fail) : 1;
        if (fail != 1)
        {
            // CHECK CONDITION, fixed-format sense: ILLEGAL REQUEST or NOT READY
            uint8_t *s = (uint8_t *)io->sbp;
            memset(s, 0, io->mx_sb_len);
            s[0] = 0x70; s[2] = fail == 0 ? 0x05 : 0x02; s[7] = 10;
            io->status = 0x02; io->sb_len_wr = 18;
            reads++;
            return 0;
        }
        reads++;
        if (lba > max_lba_read) max_lba_read = lba;
        if (stuck_after_far && lba > 50000) { stuck_after_far = 0; stuck = 1; }
        if (lba == bad2_lba && bad2_seen++) { io->status = 2; return 0; }
        if (lba == bad_lba || lba >= disc_len + disc_audio_after) { io->status = 2; return 0; }
        for (int i = 0; i < k; i++)
        {
            uint8_t *s = (uint8_t *)io->dxferp + 2352 * i;
            fill_sector(lba + i, s);
            if (lba + i == 16 && (stale16 == 2 || (stale16 && lba == 16)))
                memset(s + 16, 0, 2352 - 16);       // header right, payload zeros
            if (lba + i == 0 && blank0) memset(s + 16, 0, 2352 - 16);
            if (stuck && lba + i < 50000) memset(s + 16, 0, 2352 - 16);
            if (lba + i >= zero_lo && lba + i < zero_hi) memset(s + 16, 0, 2352 - 16);
        }
        return 0;
    }
    if (req == CDROMREADTOCHDR)
    {
        struct cdrom_tochdr *h = (struct cdrom_tochdr *)arg;
        h->cdth_trk0 = 1; h->cdth_trk1 = disc_audio_after ? 2 : 1;
        return 0;
    }
    if (req == CDROMREADTOCENTRY)
    {
        struct cdrom_tocentry *e = (struct cdrom_tocentry *)arg;
        if (e->cdte_track == 1) { e->cdte_addr.lba = 0; e->cdte_ctrl = CDROM_DATA_TRACK; return 0; }
        if (e->cdte_track == 2 && disc_audio_after) { e->cdte_addr.lba = disc_len; e->cdte_ctrl = 0; return 0; }
        if (e->cdte_track == CDROM_LEADOUT) { e->cdte_addr.lba = disc_len + disc_audio_after; return 0; }
        return -1;
    }
    return -1;
}

unsigned char charfont[256][8];   // dvd_mountname.cpp's font target (staged header is empty)
#include "dvd_mountname.cpp"
#include "dvd_vcd_detect.cpp"

static void reset_disc(void)
{
    disc_sig = "CD-I "; disc_len = 330000; disc_audio_after = 0;
    mpeg_lo = 5218; mpeg_hi = 330000; mpeg_form1 = 0; readcd_ok = 1; samples_fail = 0; bad_lba = -1; bad2_lba = -1; bad2_seen = 0; zero_lo = zero_hi = -1;
    stale16 = 0; blank0 = 0; stuck = 0; stuck_after_far = 0; respins = 0;
    fs = 0; fs_film_first = 0; fs_bumper = 4249; fs_film = 5218; intro_lo = intro_hi = 0;
    fs_pt_size = 0; fs_dir_secs = 1; fs_bulk_dirs = 0; fs_bulk_files = 50;
    reads = 0; max_lba_read = -1;
}

int main(void)
{
    char lab[64];
    int st = 0;
    const char *why = 0;
    const int max_reads = 3 + DVD_CDI_SAMPLES * DVD_CDI_RUN;   // label twice + every sample
                                                               // + the span's first frame

    printf("=== [1] a CD-i Digital Video disc (HFRO's layout) ===\n");
    reset_disc();
    check("[1] CD-i movie: recognised", dvd_cdi_probe(7, lab, sizeof(lab), &st, &why), 1);
    check("[1] CD-i movie: named from its disc label", !strcmp(lab, "TOP_GUN"), 1);
    check("[1] reads bounded", reads <= max_reads, 1);

    printf("=== [2] a CD-i game: the label, no MPEG ===\n");
    reset_disc(); mpeg_lo = mpeg_hi = 0;
    check("[2] CD-i game: not a movie", dvd_cdi_probe(7, lab, sizeof(lab), &st, &why), 0);
    check("[2] CD-i game: no label handed out", lab[0], 0);
    check("[2] every sample read, and no more", reads, max_reads - 2);

    printf("=== [3] MPEG at only one sample point ===\n");
    for (int q = 1; q <= DVD_CDI_SAMPLES; q++)
    {
        reset_disc();
        int at = (int)((int64_t)disc_len * q / (DVD_CDI_SAMPLES + 1));
        mpeg_lo = at + DVD_CDI_RUN - 1; mpeg_hi = at + DVD_CDI_RUN;   // last sector of that run only
        char what[80];
        snprintf(what, sizeof(what), "[3] MPEG only in the last sector of sample %d", q);
        check(what, dvd_cdi_probe(7, lab, sizeof(lab), &st, &why), 1);
    }

    printf("=== [4] a pack start in a Form 1 sector is not MPEG ===\n");
    reset_disc(); mpeg_form1 = 1;
    check("[4] Form 1 'MPEG' refused", dvd_cdi_probe(7, lab, sizeof(lab), &st, &why), 0);

    printf("=== [5] an ISO9660 PVD is not a CD-i disc label ===\n");
    reset_disc(); disc_sig = "CD001";
    check("[5] CD001 at sector 16: not CD-i", dvd_cdi_probe(7, lab, sizeof(lab), &st, &why), 0);
    check("[5] ...decided on the label alone (one read)", reads, 1);

    printf("=== [6] the drive refuses READ CD ===\n");
    reset_disc(); readcd_ok = 0;
    check("[6] READ CD refused: a verdict, not CD-i", dvd_cdi_probe(7, lab, sizeof(lab), &st, &why), 0);

    printf("=== [6b] the drive is busy (NOT READY) ===\n");
    reset_disc(); readcd_ok = -1;
    check("[6b] NOT READY: no verdict", dvd_cdi_probe(7, lab, sizeof(lab), &st, &why), -1);

    printf("=== [6c] the label reads, no sample does ===\n");
    reset_disc(); samples_fail = -1;
    check("[6c] every sample NOT READY: no verdict", dvd_cdi_probe(7, lab, sizeof(lab), &st, &why), -1);
    check("[6c] ...no label handed out", lab[0], 0);

    printf("=== [7] samples stay inside the data span ===\n");
    reset_disc(); disc_len = 200000; disc_audio_after = 100000;
    mpeg_lo = 200000; mpeg_hi = 300000;    // "MPEG" only past the data track
    check("[7] MPEG only in the CD-DA track's range: not sampled", dvd_cdi_probe(7, lab, sizeof(lab), &st, &why), 0);
    check("[7] no sample past the data span", max_lba_read < 200000, 1);

    printf("=== [8] a scratched sample sector ===\n");
    reset_disc();
    int at1 = (int)((int64_t)disc_len / (DVD_CDI_SAMPLES + 1));
    mpeg_lo = at1; mpeg_hi = at1 + 2; bad_lba = at1;
    check("[8] first sector of the run unreadable, the next is MPEG", dvd_cdi_probe(7, lab, sizeof(lab), &st, &why), 1);

    printf("=== [9] a CD-i game whose samples are refused ===\n");
    // Refused (ILLEGAL REQUEST) sample reads are answers: no MPEG came back.
    reset_disc(); samples_fail = 2;
    check("[9] samples refused: a verdict, not a movie", dvd_cdi_probe(7, lab, sizeof(lab), &st, &why), 0);
    printf("=== [10] the drive returns sector 16 as zeros (rig, 2026-12-12) ===\n");
    reset_disc(); stale16 = 1;
    check("[10] a read starting at 16 is zeros: re-read from 15, CD-i", dvd_cdi_probe(7, lab, sizeof(lab), &st, &why), 1);
    check("[10] ...and named from the re-read", strcmp(lab, "TOP_GUN"), 0);
    reset_disc(); stale16 = 2;
    check("[10b] sector 16 zeros every way: no verdict, retried", dvd_cdi_probe(7, lab, sizeof(lab), &st, &why), -1);

    printf("=== [11] a movie whose first frame the drive will not serve yet (rig, 2026-12-13) ===\n");
    // The core decides the mount from the span's first frame; mounted while it is
    // refused or blank, the disc never plays. No verdict: the next scan asks again.
    reset_disc(); bad_lba = 0;
    check("[11] first frame refused: no verdict, retried", dvd_cdi_probe(7, lab, sizeof(lab), &st, &why), -1);
    reset_disc(); blank0 = 1;
    check("[11b] first frame blank: no verdict, retried", dvd_cdi_probe(7, lab, sizeof(lab), &st, &why), -1);

    printf("=== [12] the rig's stuck drive (2026-12-13): blank until a respin ===\n");
    reset_disc(); stuck = 1;
    check("[12] stuck from the start: the label is respun, CD-i", dvd_cdi_probe(7, lab, sizeof(lab), &st, &why), 1);
    check("[12] ...one respin", respins, 1);
    // the real trigger: the probe's own samples far out leave the start blank
    reset_disc(); stuck_after_far = 1;
    check("[12b] stuck by the samples: the first frame is respun, CD-i", dvd_cdi_probe(7, lab, sizeof(lab), &st, &why), 1);
    check("[12b] ...one respin", respins, 1);
    reset_disc();
    check("[12c] a healthy drive is never respun", dvd_cdi_probe(7, lab, sizeof(lab), &st, &why) == 1 && respins == 0, 1);

    printf("=== [13] where the film starts (the CD-i directory) ===\n");
    // HFRO disc 1: ~18 s of black on the rig while the core read the player
    // program in front of the film (2026-12-13).
#define HFRO() do { reset_disc(); fs = 1; intro_lo = 4249; intro_hi = 5016; } while (0)
    HFRO();
    check("[13] HFRO layout: CD-i", dvd_cdi_probe(7, lab, sizeof(lab), &st, &why), 1);
    check("[13] ...starts at the intro (BUMPER.DAT), not 0 or the film", st, 4249);
    check("[13] ...nothing to explain", why && !why[0], 1);
    check("[13] ...no respin on a healthy drive", respins, 0);
    HFRO(); fs_film_first = 1;
    dvd_cdi_probe(7, lab, sizeof(lab), &st, &why);
    check("[13b] the film's directory walked first: still the intro", st, 4249);
    reset_disc();
    dvd_cdi_probe(7, lab, sizeof(lab), &st, &why);
    check("[13c] no path table: the span's first sector", st, 0);
    check("[13c] ...and why", !strcmp(why, "no path table"), 1);
    HFRO(); bad_lba = FS_PT;
    check("[13d] path table unreadable: still CD-i", dvd_cdi_probe(7, lab, sizeof(lab), &st, &why), 1);
    check("[13d] ...from the span's first sector", st, 0);
    HFRO(); bad_lba = FS_CDI;
    dvd_cdi_probe(7, lab, sizeof(lab), &st, &why);
    check("[13d2] a directory unreadable: the span's first sector", st, 0);
    HFRO(); bad_lba = 26;
    dvd_cdi_probe(7, lab, sizeof(lab), &st, &why);
    check("[13d3] a file in front of the film unreadable: the span's first sector", st, 0);
    // the samples far out leave the start blank: the walk respins once and goes on
    HFRO(); stuck_after_far = 1;
    check("[13e] stuck by the samples: CD-i", dvd_cdi_probe(7, lab, sizeof(lab), &st, &why), 1);
    check("[13e] ...the walk respun once and found the intro", st, 4249);
    check("[13e] ...one respin in all", respins, 1);
    // read once by the walk, then refused: the core's first frame is the film's
    HFRO(); bad2_lba = 4249;
    check("[13f] the film's first frame refused: no verdict, retried",
          dvd_cdi_probe(7, lab, sizeof(lab), &st, &why), -1);
    HFRO(); intro_lo = intro_hi = 0; fs_film = 5100;   // no file opens with MPEG
    dvd_cdi_probe(7, lab, sizeof(lab), &st, &why);
    check("[13g] no file opens with MPEG: the span's first sector", st, 0);
    HFRO(); fs_pt_size = 2050;
    dvd_cdi_probe(7, lab, sizeof(lab), &st, &why);
    check("[13h] path table over the walk's bound: the span's first sector", st, 0);
    check("[13h] ...and why", !strcmp(why, "path table over one sector"), 1);
    HFRO(); fs_dir_secs = 9;
    dvd_cdi_probe(7, lab, sizeof(lab), &st, &why);
    check("[13i] a directory over the walk's bound: the span's first sector", st, 0);
    HFRO(); fs_bulk_dirs = 11;                         // 550 more files
    dvd_cdi_probe(7, lab, sizeof(lab), &st, &why);
    check("[13j] more files than the walk holds: the span's first sector", st, 0);
    check("[13j] ...and why", !strcmp(why, "more files than the walk holds"), 1);
    HFRO(); fs_bulk_dirs = 9;                          // 450 more: within the bound
    dvd_cdi_probe(7, lab, sizeof(lab), &st, &why);
    check("[13k] 450 more files: still found", st, 4249);
    HFRO(); fs_bulk_dirs = 62;                         // 65 directories in all
    fs_bulk_files = 1;
    dvd_cdi_probe(7, lab, sizeof(lab), &st, &why);
    check("[13l] more directories than the walk holds: the span's first sector", st, 0);
    check("[13l] ...and why", !strcmp(why, "more directories than the walk holds"), 1);

    // Two files in front of the film whose first sectors really are blank: the walk
    // cannot tell that from the stuck drive, so it respins -- once, then believes it.
    HFRO(); zero_lo = 25; zero_hi = 27;
    dvd_cdi_probe(7, lab, sizeof(lab), &st, &why);
    check("[13m] blank files in front: still the intro", st, 4249);
    check("[13m] ...one respin, not one per blank sector", respins, 1);

    printf("\n=== dvd_cdi tests: %d error(s) ===\n", errs);
    if (errs) { printf("FAILED\n"); return 1; }
    printf("PASS\n");
    return 0;
}

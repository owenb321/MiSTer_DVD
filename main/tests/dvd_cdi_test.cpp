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
static int stale16 = 0;                 // a read STARTING at 16 returns zeros (GOOD status);
                                        // 2: so does sector 16 in any read
static int blank0 = 0;                  // sector 0 reads GOOD with header only (zeros)
static int stuck = 0;                   // the rig's stuck drive: sectors near the START
                                        // (< 50000) read blank until a STOP+START UNIT;
                                        // far ones still read (MEASURED, 2026-12-13)
static int stuck_after_far = 0;         // ...and it gets stuck after a read past LBA 50000
static int respins = 0;
static int reads = 0, max_lba_read = -1;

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
        if (lba == bad_lba || lba >= disc_len + disc_audio_after) { io->status = 2; return 0; }
        for (int i = 0; i < k; i++)
        {
            uint8_t *s = (uint8_t *)io->dxferp + 2352 * i;
            fill_sector(lba + i, s);
            if (lba + i == 16 && (stale16 == 2 || (stale16 && lba == 16)))
                memset(s + 16, 0, 2352 - 16);       // header right, payload zeros
            if (lba + i == 0 && blank0) memset(s + 16, 0, 2352 - 16);
            if (stuck && lba + i < 50000) memset(s + 16, 0, 2352 - 16);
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
    mpeg_lo = 5218; mpeg_hi = 330000; mpeg_form1 = 0; readcd_ok = 1; samples_fail = 0; bad_lba = -1;
    stale16 = 0; blank0 = 0; stuck = 0; stuck_after_far = 0; respins = 0;
    reads = 0; max_lba_read = -1;
}

int main(void)
{
    char lab[64];
    const int max_reads = 3 + DVD_CDI_SAMPLES * DVD_CDI_RUN;   // label twice + every sample
                                                               // + the span's first frame

    printf("=== [1] a CD-i Digital Video disc (HFRO's layout) ===\n");
    reset_disc();
    check("[1] CD-i movie: recognised", dvd_cdi_probe(7, lab, sizeof(lab)), 1);
    check("[1] CD-i movie: named from its disc label", !strcmp(lab, "TOP_GUN"), 1);
    check("[1] reads bounded", reads <= max_reads, 1);

    printf("=== [2] a CD-i game: the label, no MPEG ===\n");
    reset_disc(); mpeg_lo = mpeg_hi = 0;
    check("[2] CD-i game: not a movie", dvd_cdi_probe(7, lab, sizeof(lab)), 0);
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
        check(what, dvd_cdi_probe(7, lab, sizeof(lab)), 1);
    }

    printf("=== [4] a pack start in a Form 1 sector is not MPEG ===\n");
    reset_disc(); mpeg_form1 = 1;
    check("[4] Form 1 'MPEG' refused", dvd_cdi_probe(7, lab, sizeof(lab)), 0);

    printf("=== [5] an ISO9660 PVD is not a CD-i disc label ===\n");
    reset_disc(); disc_sig = "CD001";
    check("[5] CD001 at sector 16: not CD-i", dvd_cdi_probe(7, lab, sizeof(lab)), 0);
    check("[5] ...decided on the label alone (one read)", reads, 1);

    printf("=== [6] the drive refuses READ CD ===\n");
    reset_disc(); readcd_ok = 0;
    check("[6] READ CD refused: a verdict, not CD-i", dvd_cdi_probe(7, lab, sizeof(lab)), 0);

    printf("=== [6b] the drive is busy (NOT READY) ===\n");
    reset_disc(); readcd_ok = -1;
    check("[6b] NOT READY: no verdict", dvd_cdi_probe(7, lab, sizeof(lab)), -1);

    printf("=== [6c] the label reads, no sample does ===\n");
    reset_disc(); samples_fail = -1;
    check("[6c] every sample NOT READY: no verdict", dvd_cdi_probe(7, lab, sizeof(lab)), -1);
    check("[6c] ...no label handed out", lab[0], 0);

    printf("=== [7] samples stay inside the data span ===\n");
    reset_disc(); disc_len = 200000; disc_audio_after = 100000;
    mpeg_lo = 200000; mpeg_hi = 300000;    // "MPEG" only past the data track
    check("[7] MPEG only in the CD-DA track's range: not sampled", dvd_cdi_probe(7, lab, sizeof(lab)), 0);
    check("[7] no sample past the data span", max_lba_read < 200000, 1);

    printf("=== [8] a scratched sample sector ===\n");
    reset_disc();
    int at1 = (int)((int64_t)disc_len / (DVD_CDI_SAMPLES + 1));
    mpeg_lo = at1; mpeg_hi = at1 + 2; bad_lba = at1;
    check("[8] first sector of the run unreadable, the next is MPEG", dvd_cdi_probe(7, lab, sizeof(lab)), 1);

    printf("=== [9] a CD-i game whose samples are refused ===\n");
    // Refused (ILLEGAL REQUEST) sample reads are answers: no MPEG came back.
    reset_disc(); samples_fail = 2;
    check("[9] samples refused: a verdict, not a movie", dvd_cdi_probe(7, lab, sizeof(lab)), 0);
    printf("=== [10] the drive returns sector 16 as zeros (rig, 2026-12-12) ===\n");
    reset_disc(); stale16 = 1;
    check("[10] a read starting at 16 is zeros: re-read from 15, CD-i", dvd_cdi_probe(7, lab, sizeof(lab)), 1);
    check("[10] ...and named from the re-read", strcmp(lab, "TOP_GUN"), 0);
    reset_disc(); stale16 = 2;
    check("[10b] sector 16 zeros every way: no verdict, retried", dvd_cdi_probe(7, lab, sizeof(lab)), -1);

    printf("=== [11] a movie whose first frame the drive will not serve yet (rig, 2026-12-13) ===\n");
    // The core decides the mount from the span's first frame; mounted while it is
    // refused or blank, the disc never plays. No verdict: the next scan asks again.
    reset_disc(); bad_lba = 0;
    check("[11] first frame refused: no verdict, retried", dvd_cdi_probe(7, lab, sizeof(lab)), -1);
    reset_disc(); blank0 = 1;
    check("[11b] first frame blank: no verdict, retried", dvd_cdi_probe(7, lab, sizeof(lab)), -1);

    printf("=== [12] the rig's stuck drive (2026-12-13): blank until a respin ===\n");
    reset_disc(); stuck = 1;
    check("[12] stuck from the start: the label is respun, CD-i", dvd_cdi_probe(7, lab, sizeof(lab)), 1);
    check("[12] ...one respin", respins, 1);
    // the real trigger: the probe's own samples far out leave the start blank
    reset_disc(); stuck_after_far = 1;
    check("[12b] stuck by the samples: the first frame is respun, CD-i", dvd_cdi_probe(7, lab, sizeof(lab)), 1);
    check("[12b] ...one respin", respins, 1);
    reset_disc();
    check("[12c] a healthy drive is never respun", dvd_cdi_probe(7, lab, sizeof(lab)) == 1 && respins == 0, 1);

    printf("\n=== dvd_cdi tests: %d error(s) ===\n", errs);
    if (errs) { printf("FAILED\n"); return 1; }
    printf("PASS\n");
    return 0;
}

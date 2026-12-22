// dvd_phys_test.cpp — the slot-ownership rules for the optical drive.
//
// dvd_phys shares slot 0 with every image the user can load, and it got that
// wrong twice in one field report (an MGL launch with a disc in the drive):
//
//   - it auto-mounted the disc on the first poll, so a .mpg named by an MGL
//     waited minutes for CSS key extraction nobody asked for, on a disc that was
//     then replaced by the file anyway;
//   - `mounted` meant "we mounted a disc at some point", not "we still own the
//     slot", so ejecting a disc nobody was watching unmounted the file that WAS
//     playing -- freezing it -- and reset the core.
//
// Those are five interacting flags (mounted / foreign / prev_ready /
// probed_unrecognized / the launch gate) over a handful of discrete events, which
// is precisely the shape that regresses without anyone noticing. This runs on the
// host: build with main/tests/run_tests.sh.
//
// [11]-[12] cover the VCD/SVCD dispatch added alongside dvd_vcd.cpp/
// dvd_vcd_detect.cpp: a disc that fails dvd_video_probe() gets a SECOND chance
// via dvd_vcd_probe() before being rejected, and each source gets its own
// sentinel and its own teardown call.
//
// MEASURED against the pre-fix module (no foreign/ui_busy/probe gating, `mounted`
// sticky) -- both field symptoms reproduce:
//   [1] disc reads while the MGL is pending   1  (expect 0)   FAIL  } "waits for key
//   [1] mounts while the MGL is pending       1  (expect 0)   FAIL  }  extraction first"
//   [3] unmounts on eject                     1  (expect 0)   FAIL  } "playback freezes
//   [3] core resets on eject                  1  (expect 0)   FAIL  }  when the disc is out"
//   [7] disc reads over six scans             6  (expect 1)   FAIL
// [4]-[6] pass either way: they are the controls that stop the fix over-reaching,
// because every one of these bugs is trivially "fixed" by never mounting a disc.
//
// The module is #included rather than linked so the drive scan can be replaced;
// everything else is stubbed at link time. See the DVD_PHYS_TEST seam in
// dvd_phys.cpp -- it is the only conditional line in the module.

#include <stdio.h>
#include <string.h>
#include <stdint.h>
#include <time.h>
#include <sys/time.h>
#include <unistd.h>
// ⚠ These must come in BEFORE the open()/ioctl() macros below, or the macros
// mangle the system declarations (fcntl.h's open() takes a variadic third
// argument, so a two-argument macro is a hard error there).
#include <fcntl.h>
#include <sys/ioctl.h>
#include <linux/cdrom.h>
#include <scsi/sg.h>
#include <errno.h>
#include <stdint.h>

#include "dvd_phys.h"      // staged on the include path by run_tests.sh

// ---------------------------------------------------------------- fake world
static int  fake_disc_ready   = 0;   // the drive reports a disc ready
static int  fake_disc_busy    = 0;   // ...or, when not ready, NOT READY (a busy drive)
static int  fake_disc_is_dvd  = 1;   // ...and it is DVD-Video
static int  fake_disc_is_vcd  = 0;   // ...or (if not DVD-Video) a VCD/SVCD
static int  fake_disc_is_cdda = 0;   // ...or an audio CD (all mutually exclusive)
static int  fake_disc_is_vr   = 0;   // ...or a DVD-VR recorder disc
static int  vr_probe_calls    = 0;   // counted apart from probe_calls
static int  vr_close_calls    = 0;   // how often dvd_vr_close() ran
static int  fake_disc_is_cdi  = 0;   // ...or a CD-i Digital Video disc (issue #205)
static const char *fake_cdi_label = "TOP_GUN";   // its probe's label; NULL = unusable
static int  fake_cdi_unread   = 0;   // the CD-i probe cannot read the disc this many more times
static int  fake_launch_busy  = 0;   // an MGL launch is pending
static int  probe_calls       = 0;   // how often we READ the disc (either probe)
static int  vcd_close_calls   = 0;   // how often dvd_vcd_close() ran
static int  mount_calls       = 0;
static int  reset_asserts     = 0;
static char last_mount[256]   = {0};
static int  scan_calls        = 0;   // how often the drive was probed for readiness
static unsigned fake_probe_ms = 0;   // how long that probe takes (a stalled drive)
static unsigned fake_ms       = 0;   // the millisecond clock the module measures with

// The eject path opens the device by NAME and issues CDROM_LOCKDOOR/CDROMEJECT.
// Faked so the ORDER can be observed: the tray must be opened only AFTER the
// unmount, because the mounted file and the CSS session hold /dev/srN open and
// the kernel refuses to eject a busy device.
static int eject_ioctls   = 0;
static int mounts_at_eject = -1;   // mount_calls at the moment CDROMEJECT ran
// The drive-compatibility half (see drive_never_lock() / eject_scsi()): the
// kernel's tray lock must be off before any mount, and a refused CDROMEJECT must
// fall through to a direct SCSI eject.
static int eject_errno       = 0;   // CDROMEJECT fails with this (0 = it works)
static int clear_lock_calls  = 0;   // CDROM_CLEAR_OPTIONS(CDO_LOCK) seen
static int clears_at_mount   = -1;  // clear_lock_calls when the drive was last mounted
static int unlock_calls      = 0;   // CDROM_LOCKDOOR(0) seen on the scan fd
static int fake_media_changed = 0;  // the kernel's one-shot CDROM_MEDIA_CHANGED flag
static int fake_leadout = 300000;   // the disc in the drive, as its TOC says
static int fake_toc_fail = 0;       // READ TOC fails (a busy drive)
static int sg_n              = 0;   // SG_IO commands seen on the eject fd...
static unsigned char sg_cdb[8][2];  // ...each as (opcode, byte 4)
#define open(path, flags) test_open(path, flags)
#define ioctl(fd, req, arg) test_ioctl(fd, req, arg)

#define DVD_PHYS_TEST 1
static int open_ready_drive(char *out, int out_sz, int *busy)
{
    scan_calls++;
    fake_ms += fake_probe_ms;         // blocking I/O: the clock moves inside the call
    *busy = !fake_disc_ready && fake_disc_busy;
    if (!fake_disc_ready) return -1;
    if (out && out_sz > 0) { strncpy(out, "/dev/sr0", out_sz - 1); out[out_sz-1] = 0; }
    return 99;                        // a token fd; close(99) is a harmless EBADF
}

// ------------------------------------------------------------------- stubs
// Defined BEFORE the module is included, so they are in scope by the time its own
// "../../user_io.h" (staged empty on purpose) would have declared them. That is
// why there is no second copy of Main's API here to drift out of date.
char is_dvd() { return 1; }
int  dvd_video_probe(int) { probe_calls++; return fake_disc_is_dvd; }
int  dvd_vcd_probe(int) { probe_calls++; return fake_disc_is_vcd; }
int  dvd_vr_probe(int)    { vr_probe_calls++; return fake_disc_is_vr; }
int  cd_audio_probe(int) { probe_calls++; return fake_disc_is_cdda; }
static int cdi_probe_calls = 0;
static int  fake_cdi_start = -1;      // where the probe says the film starts
static const char *fake_cdi_why = "";
static int  vcd_start_hint = -2;      // the last dvd_vcd_set_start(); -2 = never called
void dvd_vcd_set_start(int lba) { vcd_start_hint = lba; }
int  dvd_cdi_probe(int, char *label, size_t n, int *start, const char **why)
{
    probe_calls++; cdi_probe_calls++;
    if (n) label[0] = 0;
    *start = -1; *why = "";
    if (fake_cdi_unread > 0) { fake_cdi_unread--; return -1; }   // a busy drive: no verdict
    if (!fake_disc_is_cdi) return 0;
    if (fake_cdi_label) snprintf(label, n, "%s", fake_cdi_label);
    *start = fake_cdi_start; *why = fake_cdi_why;
    return 1;
}
// The disc's volume label for the OSD load row ([18]). NULL = unusable (missing or
// generic), so the module must fall back to naming the kind of disc.
static const char *fake_label = "TEST_DISC";
static int label_reads = 0;
int  dvd_volume_label(int, char *out, size_t n)
{
    label_reads++;
    if (!fake_label) { if (n) out[0] = 0; return 0; }
    snprintf(out, n, "%s", fake_label);
    return 1;
}
// Counted so [7] can assert the table is pushed for a CD and NOT for a DVD --
// the core throws away any table that arrives before its mount.
static int toc_uploads = 0;
void dvd_cdda_toc_upload(void)  { toc_uploads++; }
void dvd_css_close(void) {}
// The drive_busy flag to the core ([21]): a fake of the EXT_BUS 0x7E transaction,
// modelled as the core's host_flags sees it -- the command, then one data word.
static uint16_t xfer_cmd = 0;
static int      xfer_words = 0;
static int      core_busy = 0;        // the flag as the core last latched it
static int      busy_sends = 0;       // 0x7E transactions carrying bit 0 set
static int      flag_xacts = 0;       // every 0x7E transaction
static uint16_t spi_uio_cmd_cont(uint16_t cmd) { xfer_cmd = cmd; xfer_words = 0; return 0; }
static uint16_t spi_w(uint16_t w)
{
    if (xfer_cmd == 0x7E && xfer_words++ == 0)
    {
        flag_xacts++;
        core_busy = w & 1;
        if (w & 1) busy_sends++;
    }
    return 0;
}
static void DisableIO(void) { xfer_cmd = 0; }
void dvd_vcd_close(void) { vcd_close_calls++; }
void dvd_vr_close(void)  { vr_close_calls++; }
int  dvd_launch_ui_busy(void) { return fake_launch_busy; }
static int fake_ra_busy = 0;       // the read-ahead worker is mid-read
int  dvd_ra_source_busy(void) { return fake_ra_busy; }
static long fake_ra_wait = 0;      // how long the core has been waiting on the ring
long dvd_ra_wait_ms(void) { return fake_ra_wait; }

// What a mount HOOK sees: user_io_file_mount() runs them inside itself, so
// dvd_phys_device() must already name the drive by then (dvd_sstate keys a
// physical disc's save slots on it). HW-found 2026-09-26 when it did not.
const char *dvd_phys_device(void);
static int  sentinel_mounts  = 0;
static int  sentinel_no_dev  = 0;
const char *dvd_phys_label(void);
static char label_at_mount[64] = {0};   // what the load row would be told, AT the mount
int user_io_file_mount(const char *name, unsigned char index = 0, char = 0, int = 0)
{
    mount_calls++;
    if (name && !strcmp(name, "*DVD_PHYS*")) {
        sentinel_mounts++;
        const char *d = dvd_phys_device();
        if (!d || !*d) sentinel_no_dev++;
    }
    if (name && name[0] == '*') snprintf(label_at_mount, sizeof(label_at_mount), "%s", dvd_phys_label());
    if (name && name[0] == '*') clears_at_mount = clear_lock_calls;   // a drive sentinel
    snprintf(last_mount, sizeof(last_mount), "%s", name ? name : "");
    dvd_phys_note_mount(name, index);   // Main calls this at the top of the real one
    return 1;
}
void user_io_status_set(const char *name, uint32_t value, int = 0)
{
    if (!strcmp(name, "[0]") && value) reset_asserts++;
}

// The module reads the wall clock; the harness owns it so every tick is a real
// scan rather than one the 1 Hz gate throws away. Defined after <time.h> so the
// macro cannot mangle the real declaration.
static time_t fake_now = 1000;
#define time(p) (fake_now)
#define gettimeofday(tv, tz) (((tv)->tv_sec = fake_ms / 1000), \
                              ((tv)->tv_usec = (fake_ms % 1000) * 1000), 0)

static int test_open(const char *path, int flags)
{
    (void)flags;
    // only the eject path opens by name here
    return (path && path[0] == '/') ? 98 : -1;
}
// The module passes ints for the cdrom ioctls and a pointer for SG_IO, so the
// fake takes either through one integer and casts back where it must.
static int test_ioctl_impl(int fd, unsigned long req, uintptr_t arg)
{
    if (req == CDROM_CLEAR_OPTIONS && arg == CDO_LOCK) clear_lock_calls++;
    if (fd == 99 && req == CDROM_LOCKDOOR && arg == 0) unlock_calls++;
    if (req == CDROM_GET_CAPABILITY) return CDC_OPEN_TRAY | CDC_LOCK;
    if (fd == 99 && req == CDROM_MEDIA_CHANGED)
    {
        int was = fake_media_changed; fake_media_changed = 0; return was;   // read once
    }
    if (fd == 99 && req == CDROMREADTOCHDR)
    {
        if (fake_toc_fail) return -1;
        struct cdrom_tochdr *h = (struct cdrom_tochdr *)arg; h->cdth_trk0 = 1; h->cdth_trk1 = 1;
    }
    if (fd == 99 && req == CDROMREADTOCENTRY)
    {
        if (fake_toc_fail) return -1;
        ((struct cdrom_tocentry *)arg)->cdte_addr.lba = fake_leadout;
    }
    if (fd == 98 && req == CDROMEJECT)
    {
        eject_ioctls++; mounts_at_eject = mount_calls;
        if (eject_errno) { errno = eject_errno; return -1; }
    }
    if (fd == 98 && req == SG_IO)
    {
        sg_io_hdr_t *io = (sg_io_hdr_t *)arg;
        if (sg_n < 8) { sg_cdb[sg_n][0] = io->cmdp[0]; sg_cdb[sg_n][1] = io->cmdp[4]; }
        sg_n++;
        io->info = SG_INFO_OK;
    }
    return 0;
}
template <class T> static int test_ioctl(int fd, unsigned long req, T arg)
{
    return test_ioctl_impl(fd, req, (uintptr_t)arg);
}

#include "dvd_phys.cpp"

// ------------------------------------------------------------------ harness
static int errs = 0;
static void check(const char *what, long got, long want)
{
    if (got != want) { printf("  FAIL %-46s got %ld, want %ld\n", what, got, want); errs++; }
    else             { printf("  ok   %-46s %ld\n", what, got); }
}

// The tick rate-limits itself, and the period varies (1 s normally, 5 s while
// somebody else owns the slot, backing off further if the drive probe turns out to
// be slow). So the harness walks the clock in seconds and lets the module decide
// when to scan, rather than assuming one tick == one scan.
static void run_for(int seconds)
{
    for (int i = 0; i < seconds; i++) { fake_now += 1; dvd_phys_tick(); }
}

// How long a disc may sit in the drive before we notice it. The scan backs off to
// at most this, so nothing may take longer.
#define NOTICE_WINDOW_S 10

static void reset_counters(void)
{
    probe_calls = mount_calls = reset_asserts = vcd_close_calls = cdi_probe_calls = 0; last_mount[0] = 0;
    toc_uploads = 0;
}

int main(void)
{
    printf("=== [1] MGL launch with a disc in the drive: no disc reads, no mount ===\n");
    fake_disc_ready = 1; fake_launch_busy = 1;
    reset_counters();
    run_for(5);                                // five seconds of MGL delay
    check("[1] disc reads while the MGL is pending", probe_calls, 0);
    check("[1] mounts while the MGL is pending",     mount_calls, 0);

    printf("=== [2] the MGL mounts its file: the drive stands down for good ===\n");
    dvd_phys_note_mount("/media/fat/cifs/Movies/Terminator.mpg", 0);
    fake_launch_busy = 0;
    reset_counters();
    run_for(30);                               // half a minute, disc still sitting there
    check("[2] disc reads after the file is mounted", probe_calls, 0);
    check("[2] mounts after the file is mounted",     mount_calls, 0);

    printf("=== [3] ejecting that disc must not touch the playing file ===\n");
    reset_counters();
    fake_disc_ready = 0;
    run_for(NOTICE_WINDOW_S);
    check("[3] unmounts on eject",       mount_calls,   0);
    check("[3] core resets on eject",    reset_asserts, 0);

    printf("=== [4] inserting a disc afterwards still plays it ===\n");
    reset_counters();
    fake_disc_ready = 1;
    run_for(NOTICE_WINDOW_S);
    check("[4] disc reads (probed once)", probe_calls, 1);
    check("[4] mounts",                   mount_calls, 1);
    if (strcmp(last_mount, DVD_PHYS_SENTINEL)) {
        printf("  FAIL [4] mounted %s, want the drive sentinel\n", last_mount); errs++;
    } else printf("  ok   [4] mounted the drive sentinel\n");

    printf("=== [5] ejecting the disc WE are playing does reset to idle ===\n");
    reset_counters();
    fake_disc_ready = 0;
    run_for(NOTICE_WINDOW_S);
    check("[5] unmounts", mount_calls, 1);
    check("[5] resets",   reset_asserts, 1);
    if (last_mount[0]) { printf("  FAIL [5] unmount path passed %s, want \"\"\n", last_mount); errs++; }
    else printf("  ok   [5] unmounted with an empty path\n");

    printf("=== [6] plain launch, disc in the drive: mounts, probing once ===\n");
    reset_counters();
    fake_disc_ready = 1;
    run_for(NOTICE_WINDOW_S);
    check("[6] disc reads over ten seconds", probe_calls, 1);
    check("[6] mounts",                      mount_calls, 1);
    // A DVD mounts through the same call, so the upload runs for it too. It must
    // NO-OP rather than send a stale table -- dvd_cdda_toc_upload's own
    // !g_open guard is what makes that safe, and this pins that it is called
    // exactly once either way.
    check("[6] upload attempted once",       toc_uploads, 1);

    printf("=== [7] an AUDIO CD now mounts (it did not before) ===\n");
    // eject the DVD, then present an audio CD. All four detectors run: the DVD,
    // VCD and CD-i probes reject it, cd_audio_probe() claims it.
    fake_disc_ready = 0; run_for(NOTICE_WINDOW_S);
    reset_counters();
    fake_disc_is_dvd = 0; fake_disc_is_vcd = 0; fake_disc_is_cdda = 1;
    fake_disc_ready = 1;
    run_for(30);
    check("[7] disc reads over half a minute (four detectors, once each)", probe_calls, 4);
    check("[7] mounts the audio CD",   mount_calls, 1);
    check("[7] via the SAME sentinel", !strcmp(last_mount, DVD_PHYS_SENTINEL), 1);
    check("[7] pushes the track table", toc_uploads, 1);

    printf("=== [7b] a DATA disc is still refused, and probed once per insertion ===\n");
    fake_disc_ready = 0; run_for(NOTICE_WINDOW_S);
    reset_counters();
    fake_disc_is_dvd = 0; fake_disc_is_vcd = 0; fake_disc_is_cdda = 0;
    fake_disc_ready = 1;
    run_for(30);
    check("[7b] disc reads over half a minute (four detectors, once each)", probe_calls, 4);
    check("[7b] does not mount", mount_calls, 0);

    printf("=== [8] a slow drive probe must back off ===\n");
    // The field case: a .mpg is playing, the tray is OPEN, and every probe costs
    // hundreds of ms on the same thread that feeds the decoder. Un-backed-off that
    // is ~60 blocking calls a minute, which is what froze the picture.
    fake_disc_ready = 0; run_for(NOTICE_WINDOW_S);
    dvd_phys_note_mount("/media/fat/cifs/Movies/Terminator.mpg", 0);
    fake_disc_is_dvd = 1;
    fake_probe_ms = 400;                       // an open tray, retrying
    reset_counters(); scan_calls = 0;
    run_for(60);
    if (scan_calls > 12) { printf("  FAIL [8] %d probes in 60 s, want <= 12\n", scan_calls); errs++; }
    else printf("  ok   [8] probes in 60 s of a stalled drive       %d (was 60)\n", scan_calls);

    printf("=== [9] ...and recovers once the drive settles ===\n");
    fake_probe_ms = 0;
    run_for(NOTICE_WINDOW_S);                  // let one fast probe reset the backoff
    scan_calls = 0;
    run_for(20);
    // foreign is still set (the .mpg is playing), so the floor is the 5 s
    // insertion-watch period, not 1 s. Four scans is the whole point: fast enough
    // to notice a disc, rare enough to be invisible.
    if (scan_calls < 4) { printf("  FAIL [9] %d probes in 20 s, want >= 4\n", scan_calls); errs++; }
    else printf("  ok   [9] probes in 20 s of a healthy drive       %d\n", scan_calls);

    // ---------------------------------------------------------------- [10]
    // The EJECT BUTTON. Two field reports in one: "eject does not eject the
    // disc, instead it reloads it... we see the key cracking message again and
    // the disc starts over".
    printf("=== [10] the eject button: unmount BEFORE the tray, and no re-mount ===\n");
    // Get back to a clean "we own a mounted optical disc" state.
    fake_disc_ready = 0; run_for(3);
    fake_disc_is_dvd = 1; fake_disc_ready = 1; run_for(NOTICE_WINDOW_S);
    reset_counters(); eject_ioctls = 0; mounts_at_eject = -1;
    check("[10] we own a mounted disc to start",   dvd_phys_device() != 0, 1);

    int had = dvd_phys_eject();
    check("[10] reports it ejected an optical disc", had, 1);
    check("[10] unmounted",                         mount_calls, 1);
    check("[10] reset the core to idle",            reset_asserts, 1);
    check("[10] asked the tray to open",            eject_ioctls, 1);
    // ⚠ THE ORDERING ARM. The tray must be asked to open only after the
    // unmount has released /dev/srN -- the first build ejected first and the
    // kernel refused it every time, because the CSS session still held the
    // device.
    check("[10] tray opened AFTER the unmount",     mounts_at_eject >= 1, 1);

    // ⚠ THE RE-MOUNT ARM, which is the reported symptom. The disc is STILL in
    // the drive (a tray that will not open, or simply the seconds before it
    // does), so the 1 Hz scan must not pick it straight back up -- that is the
    // "it reloads it, and cracks the keys again" report.
    reset_counters();
    run_for(NOTICE_WINDOW_S * 2);
    check("[10] does NOT re-mount the disc still in the tray", mount_calls, 0);
    check("[10] ...and does not re-crack it either",           probe_calls, 0);

    // ...but putting a disc IN afterwards still works: readiness 0 -> 1 is the
    // insertion edge, which is what clears the block.
    // ⚠ The empty-drive gap must be at least the scan FLOOR, which is 5 s while
    // `foreign` is set (dvd_phys.cpp: `period = foreign ? 5 : scan_period`).
    // A 3 s gap here left no scan to observe ready=0, so there was no edge and
    // this arm failed against correct code.
    fake_disc_ready = 0; run_for(NOTICE_WINDOW_S);
    reset_counters();
    fake_disc_ready = 1; run_for(NOTICE_WINDOW_S);
    check("[10] a fresh insertion still mounts",     mount_calls, 1);

    // ---------------------------------------------------------------- [11]
    // A VCD/SVCD (not DVD-Video) mounts via its OWN sentinel, tried only
    // after dvd_video_probe() rejects the disc.
    printf("=== [11] a VCD/SVCD (not DVD-Video) mounts via its own sentinel ===\n");
    fake_disc_ready = 0; run_for(NOTICE_WINDOW_S);
    reset_counters();
    fake_disc_is_dvd = 0; fake_disc_is_vcd = 1; fake_disc_ready = 1;
    run_for(NOTICE_WINDOW_S);
    check("[11] disc reads (both detectors, once each)", probe_calls, 2);
    check("[11] mounts",                                 mount_calls, 1);
    if (strcmp(last_mount, DVD_PHYS_VCD_SENTINEL)) {
        printf("  FAIL [11] mounted %s, want the VCD sentinel\n", last_mount); errs++;
    } else printf("  ok   [11] mounted the VCD sentinel\n");
    check("[11] a VCD is not asked the CD-i question", cdi_probe_calls, 0);

    // --------------------------------------------------------------- [11b]
    // A CD-i Digital Video disc (issue #205): no ISO9660 VCD tree, so dvd_vcd_probe()
    // refuses it, and it was "not mounting" until dvd_cdi_probe(). It must ride the
    // VCD source (the .cue route's CDI/2352 has since issue #188) and must be claimed
    // BEFORE the audio-CD probe, which would otherwise never be reached anyway.
    printf("=== [11b] a CD-i Digital Video disc mounts via the VCD sentinel ===\n");
    fake_disc_ready = 0; run_for(NOTICE_WINDOW_S);
    reset_counters();
    fake_disc_is_dvd = 0; fake_disc_is_vcd = 0; fake_disc_is_cdi = 1; fake_disc_ready = 1;
    fake_cdi_start = 4249;
    run_for(NOTICE_WINDOW_S);
    check("[11b] CD-i: the source starts at the film (the probe's start)", vcd_start_hint, 4249);
    check("[11b] CD-i: disc reads (DVD, VCD, CD-i; not the audio CD probe)", probe_calls, 3);
    check("[11b] CD-i: mounts", mount_calls, 1);
    check("[11b] CD-i: mounted the VCD sentinel", !strcmp(last_mount, DVD_PHYS_VCD_SENTINEL), 1);
    check("[11b] CD-i: named by its own probe's label", !strcmp(dvd_phys_label(), "TOP_GUN"), 1);
    fake_disc_ready = 0; run_for(NOTICE_WINDOW_S);
    fake_disc_is_cdi = 0; fake_disc_is_vcd = 1;
    fake_disc_ready = 1; run_for(NOTICE_WINDOW_S);   // back to [11]'s mounted VCD for [12]
    check("[11b] a VCD after it: no CD-i start inherited", vcd_start_hint, -1);
    fake_cdi_start = -1;

    // ---------------------------------------------------------------- [12]
    // Ejecting a mounted VCD/SVCD must release ITS OWN source, not just
    // dvd_css_close() -- the teardown path is shared with DVD-Video and it
    // is easy to forget the second module's cleanup call.
    printf("=== [12] ejecting a mounted VCD/SVCD releases its own source too ===\n");
    reset_counters();
    int had_vcd = dvd_phys_eject();
    check("[12] reports it ejected an optical disc", had_vcd, 1);
    check("[12] dvd_vcd_close was called",           vcd_close_calls, 1);

    // ---------------------------------------------------------------- [13]
    // The read-ahead's worker is reading the disc we mounted. A drive serialises
    // commands, so a readiness probe issued now would queue behind that read and
    // block the poll thread -- the thread serving the core out of the ring -- for
    // as long as the read takes (a layer refocus, a scratch retry). Don't probe.
    printf("=== [13] no drive probe while the read-ahead is mid-read ===\n");
    fake_disc_ready = 0; run_for(NOTICE_WINDOW_S);
    fake_disc_is_dvd = 1; fake_disc_is_vcd = 0; fake_disc_ready = 1;
    run_for(NOTICE_WINDOW_S);                  // mount it: the drive owns slot 0
    reset_counters();
    scan_calls = 0;
    fake_ra_busy = 1;
    run_for(NOTICE_WINDOW_S);
    check("[13] drive probes while a read is in flight", scan_calls, 0);
    // CONTROL: once the drive goes quiet, an eject is still noticed.
    fake_ra_busy = 0; fake_disc_ready = 0;
    run_for(NOTICE_WINDOW_S);
    check("[13] ...and the eject is still noticed after", reset_asserts > 0, 1);

    // [14] A skipped probe keeps its slot. The worker is busy at this tick and idle
    // at the NEXT one inside the same second (a gap between failed reads): the
    // probe must run then, not a whole scan period later. Spending the slot on the
    // skip is what let the drive's own eject button go unnoticed for ~8 s.
    printf("=== [14] a skipped probe retries on the next poll pass ===\n");
    fake_disc_ready = 1;
    run_for(NOTICE_WINDOW_S);                  // mounted again
    run_for(3);                                // settle into the 1 s scan cadence
    scan_calls = 0;
    fake_now += 1;
    fake_ra_busy = 1; dvd_phys_tick();         // busy: skipped
    fake_ra_busy = 0; dvd_phys_tick();         // same second, now idle
    check("[14] probes in the second the worker went idle", scan_calls, 1);

    // ---------------------------------------------------------------- [15]
    // The kernel locks the tray on every non-O_NONBLOCK open while the drive's
    // CDO_LOCK option is set, which libdvdcss's open is. A drive that obeys the
    // lock then ignores its own button for the whole session. The option must be
    // cleared BEFORE the mount opens the drive, on every insertion.
    printf("=== [15] the tray lock is off before the drive is mounted ===\n");
    fake_disc_ready = 0; run_for(NOTICE_WINDOW_S);
    clear_lock_calls = 0; clears_at_mount = -1; unlock_calls = 0; reset_counters();
    fake_disc_is_dvd = 1; fake_disc_ready = 1;
    run_for(NOTICE_WINDOW_S);
    check("[15] the disc was mounted",                     mount_calls, 1);
    check("[15] kernel lock cleared before the mount",     clears_at_mount >= 1, 1);
    check("[15] a held lock released on the insertion",   unlock_calls >= 1, 1);
    // udev locks the tray after EVERY media change (cdrom_id --lock-media), on
    // its own schedule, so an unlock at the insertion edge alone loses that race.
    // Every ready scan must release it again while the disc sits there.
    int u = unlock_calls, s0 = scan_calls;
    run_for(NOTICE_WINDOW_S);
    check("[15] udev's lock released on every scan",       unlock_calls - u, scan_calls - s0);
    check("[15] ...and there were scans to release it on", scan_calls - s0 >= 3, 1);

    // ---------------------------------------------------------------- [16]
    // CDROMEJECT is refused by the kernel before the drive hears of it (ENOSYS
    // for a drive that misreports its mechanism, EBUSY for another open handle).
    // The eject must then go to the drive directly: ALLOW, START, LoEj.
    printf("=== [16] a refused CDROMEJECT falls back to a direct SCSI eject ===\n");
    const int refusals[2] = { ENOSYS, EBUSY };
    for (int r = 0; r < 2; r++)
    {
        fake_disc_ready = 0; run_for(NOTICE_WINDOW_S);
        fake_disc_ready = 1; run_for(NOTICE_WINDOW_S);
        check("[16] we own a mounted disc to start",       dvd_phys_device() != 0, 1);
        eject_errno = refusals[r]; sg_n = 0; memset(sg_cdb, 0, sizeof(sg_cdb));
        dvd_phys_eject();
        printf("  (CDROMEJECT refused with errno %d)\n", refusals[r]);
        check("[16] direct SCSI eject sent",               sg_n, 3);
        check("[16] first ALLOW MEDIUM REMOVAL (allow)",   sg_cdb[0][0] == 0x1E && sg_cdb[0][1] == 0, 1);
        check("[16] last command is START STOP UNIT LoEj", sg_cdb[2][0] == 0x1B && sg_cdb[2][1] == 0x02, 1);
    }
    // CONTROL: a CDROMEJECT that works sends nothing else.
    fake_disc_ready = 0; run_for(NOTICE_WINDOW_S);
    fake_disc_ready = 1; run_for(NOTICE_WINDOW_S);
    eject_errno = 0; sg_n = 0;
    dvd_phys_eject();
    check("[16] no SCSI fallback when CDROMEJECT works",   sg_n, 0);

    printf("=== [17] the mount hooks can see the drive ===\n");
    check("[17] sentinel mounts exercised (precondition)", sentinel_mounts > 0, 1);
    check("[17] mounts whose hooks saw no device", sentinel_no_dev, 0);

    // ---------------------------------------------------------------- [18]
    // The OSD load row names the disc in the drive (dvd_mountname.h). The name must
    // be chosen BEFORE the mount, because the hook inside user_io_file_mount() reads
    // it there; and an audio CD, which has no ISO9660 volume, is never read for one.
    printf("=== [18] the load row's name for the disc, set before the mount ===\n");
    struct { int dvd, vcd, cdda, cdi; const char *lab; const char *want; int reads; } lc[] = {
        { 1, 0, 0, 0, "TEST_DISC", "TEST_DISC",         1 },
        { 1, 0, 0, 0, 0,           "DVD in drive",      1 },
        { 0, 1, 0, 0, "MY_VCD",    "MY_VCD",            1 },
        { 0, 1, 0, 0, 0,           "Video CD in drive", 1 },
        { 0, 0, 1, 0, "IGNORED",   "Audio CD in drive", 0 },
        // CD-i: named from its probe's READ CD of the label, never a READ(10)
        { 0, 0, 0, 1, "TOP_GUN",   "TOP_GUN",           0 },
        { 0, 0, 0, 1, 0,           "Video CD in drive", 0 },
    };
    // (a DVD-VR disc is UDF-only, so it is never read for an ISO9660 label: [V1])
    for (unsigned i = 0; i < sizeof(lc) / sizeof(lc[0]); i++)
    {
        fake_disc_ready = 0; run_for(NOTICE_WINDOW_S);
        fake_disc_is_dvd = lc[i].dvd; fake_disc_is_vcd = lc[i].vcd; fake_disc_is_cdda = lc[i].cdda;
        fake_disc_is_cdi = lc[i].cdi; fake_cdi_label = lc[i].lab;
        fake_label = lc[i].lab; label_reads = 0; label_at_mount[0] = 0;
        fake_disc_ready = 1; run_for(NOTICE_WINDOW_S);
        char what[80];
        snprintf(what, sizeof(what), "[18] %s, label %s: named at the mount",
                 lc[i].dvd ? "DVD" : lc[i].vcd ? "VCD" : lc[i].cdi ? "CD-i" : "CD-DA", lc[i].lab ? "usable" : "unusable");
        check(what, !strcmp(label_at_mount, lc[i].want), 1);
        if (strcmp(label_at_mount, lc[i].want)) printf("       got \"%s\", want \"%s\"\n", label_at_mount, lc[i].want);
        snprintf(what, sizeof(what), "[18] %s: label reads", lc[i].dvd ? "DVD" : lc[i].vcd ? "VCD" : lc[i].cdi ? "CD-i" : "CD-DA");
        check(what, label_reads, lc[i].reads);
    }
    fake_disc_is_dvd = 1; fake_disc_is_vcd = 0; fake_disc_is_cdda = 0; fake_disc_is_cdi = 0;
    fake_label = "TEST_DISC"; fake_cdi_label = "TOP_GUN";

    // ---------------------------------------------------------------- [19]
    // Rig, 2026-12-12: a CD-i disc that went in while the core ran was refused for
    // good. udev's blkid kept the drive busy failing READ(10)s for ~90 s, and the
    // CD-i probe's READ CD failed inside that window. "Could not read" (-1) is no
    // verdict: no latch, ask again on a later scan.
    printf("=== [19] an unreadable CD-i probe is retried, not refused ===\n");
    fake_disc_ready = 0; run_for(NOTICE_WINDOW_S);
    fake_disc_is_dvd = 0; fake_disc_is_vcd = 0; fake_disc_is_cdi = 1; fake_cdi_unread = 5;
    reset_counters();
    fake_disc_ready = 1; run_for(3 * NOTICE_WINDOW_S);
    check("[19] unreadable 5 times, then it reads: mounts", mount_calls, 1);
    check("[19] ...as the VCD sentinel", !strcmp(last_mount, DVD_PHYS_VCD_SENTINEL), 1);
    check("[19] ...after asking 6 times", cdi_probe_calls, 6);

    printf("=== [19b] a disc that never reads is latched after the retries ===\n");
    fake_disc_ready = 0; run_for(NOTICE_WINDOW_S);
    fake_cdi_unread = 1000000;
    reset_counters();
    fake_disc_ready = 1; run_for(4 * DVD_PHYS_UNREAD_RETRIES);
    check("[19b] never mounts", mount_calls, 0);
    check("[19b] asked exactly retries + 1 times", cdi_probe_calls, DVD_PHYS_UNREAD_RETRIES + 1);
    run_for(4 * DVD_PHYS_UNREAD_RETRIES);
    check("[19b] ...and then left alone", cdi_probe_calls, DVD_PHYS_UNREAD_RETRIES + 1);

    printf("=== [19c] a busy spell is not a new insertion (the latch holds) ===\n");
    fake_disc_ready = 0; fake_disc_busy = 1; run_for(NOTICE_WINDOW_S);
    fake_disc_ready = 1; fake_disc_busy = 0; run_for(NOTICE_WINDOW_S);
    check("[19c] still not asked again", cdi_probe_calls, DVD_PHYS_UNREAD_RETRIES + 1);
    fake_cdi_unread = 0;

    // ---------------------------------------------------------------- [20]
    // Same rig session: the drive answered NOT READY for a while mid-film, and the
    // scan took that for an eject -- "disc removed while playing it", a teardown to
    // idle, then a remount from the start. Busy is not empty.
    printf("=== [20] a busy drive mid-play is held, not torn down ===\n");
    fake_disc_ready = 0; run_for(NOTICE_WINDOW_S);
    fake_disc_ready = 1; run_for(NOTICE_WINDOW_S);           // the CD-i disc mounts
    reset_counters();
    fake_disc_ready = 0; fake_disc_busy = 1; run_for(DVD_PHYS_BUSY_HOLD_S - 20);
    check("[20] busy for a while: no teardown", reset_asserts, 0);
    check("[20] ...the source left open", vcd_close_calls, 0);
    fake_disc_ready = 1; fake_disc_busy = 0; run_for(NOTICE_WINDOW_S);
    check("[20] ready again: no remount", mount_calls, 0);
    check("[20] ...and no re-probe", probe_calls, 0);

    printf("=== [20b] busy past the hold is a removal ===\n");
    reset_counters();
    fake_disc_ready = 0; fake_disc_busy = 1; run_for(DVD_PHYS_BUSY_HOLD_S + 2 * NOTICE_WINDOW_S);
    check("[20b] stuck busy: back to idle", reset_asserts > 0, 1);
    check("[20b] ...its source released", vcd_close_calls, 1);

    printf("=== [20c] a real removal is still immediate ===\n");
    fake_disc_busy = 0; fake_disc_ready = 1; run_for(NOTICE_WINDOW_S);   // remounts
    reset_counters();
    fake_disc_ready = 0; run_for(NOTICE_WINDOW_S);
    check("[20c] no disc: torn down within the notice window", vcd_close_calls, 1);
    fake_disc_is_dvd = 1; fake_disc_is_cdi = 0;

    // ---------------------------------------------------------------- [21]
    // Asked for after the same rig session: while udev's blkid holds the drive the
    // film starts late and the OSD stalls, with nothing on screen to say why. A
    // drive that stays slow just after a disc went in raises "Disc drive busy".
    printf("=== [21] a drive slow after an insertion tells the core (DRIVE BUSY) ===\n");
    fake_probe_ms = 0;
    fake_disc_ready = 0; run_for(NOTICE_WINDOW_S);
    fake_disc_ready = 1; run_for(NOTICE_WINDOW_S);            // in, mounted, settled
    fake_disc_ready = 0; run_for(NOTICE_WINDOW_S);            // out
    busy_sends = flag_xacts = 0; core_busy = 0;
    // in, NOT READY and slow: nothing can be mounted yet, the screen is black
    fake_probe_ms = 2500; fake_disc_busy = 1; run_for(30);
    check("[21] the core is told: busy", core_busy, 1);
    check("[21] ...refreshed, not sent once (the core decays it ~3 s)", busy_sends >= 10, 1);
    // ready: the next (backed-off) scan mounts it. The raise's 18 s would run up to
    // ~8 s past that mount; HW 2026-12-19: a message raised before the mount sat
    // ~20 s over the picture.
    fake_probe_ms = 0; fake_disc_busy = 0; fake_disc_ready = 1;
    {
        int m0 = mount_calls;
        for (int i = 0; i < 2 * DVD_PHYS_SCAN_MAX_S && mount_calls == m0; i++) run_for(1);
        check("[21] ...then it mounts", mount_calls > m0, 1);
    }
    run_for(DVD_PHYS_RING_HOLD_S + 1);
    check("[21] mounted, the core not waiting: the mount lets it go", core_busy, 0);
    flag_xacts = 0; run_for(NOTICE_WINDOW_S);
    check("[21] ...and then left alone", flag_xacts, 0);

    printf("=== [21b] one slow scan (a spin-up) is not worth a notice ===\n");
    fake_disc_ready = 0; run_for(NOTICE_WINDOW_S);
    busy_sends = 0;
    fake_probe_ms = 2500; fake_disc_busy = 1; run_for(1);
    fake_probe_ms = 0; run_for(3 * NOTICE_WINDOW_S);
    check("[21b] a single slow scan: never busy", busy_sends, 0);
    fake_disc_busy = 0;

    // [21g] HW-found 2026-12-19 (PAL RGB, a CD-i CD-R cold-started a minute after
    // it went in): the scans stayed slow after the mount and DRIVE BUSY sat over the
    // playing film for ~20 s at 25 fps, 0 lates; the ring's waits were 100-260 ms.
    printf("=== [21g] mounted and playing: slow scans are not \"busy\" ===\n");
    fake_disc_ready = 0; run_for(NOTICE_WINDOW_S);
    busy_sends = 0;
    fake_disc_ready = 1; run_for(1);                          // in, mounted
    fake_probe_ms = 2500; run_for(60);                        // drive slow, core fed
    check("[21g] slow scans while mounted: never busy", busy_sends, 0);
    fake_probe_ms = 0;

    // [21c] The core waiting on the drive is what the viewer sees (a black or
    // frozen screen). HW 2026-12-13: through the blkid storm the scan is skipped
    // while the ring reads, so only the ring can say the core is still waiting
    // (the message lapsed at 27-53 s); HW 2026-12-19: the black start before the
    // card, where the core waited 1.0-3.1 s at a time, showed nothing.
    printf("=== [21c] mounted: the core waiting on the drive raises and holds it ===\n");
    fake_disc_ready = 0; run_for(NOTICE_WINDOW_S);
    core_busy = 0;
    fake_disc_ready = 1; run_for(NOTICE_WINDOW_S);            // in, fast, mounted
    check("[21c] mounted, not waiting: not busy", core_busy, 0);
    fake_ra_busy = 1; fake_ra_wait = 3000;                    // scans skipped; core waits
    run_for(1);
    check("[21c] raised by the core's wait", core_busy, 1);
    {
        int lapsed = 0;
        for (int i = 0; i < 3 * DVD_PHYS_BUSY_SHOW_S; i++) { run_for(1); if (!core_busy) lapsed++; }
        check("[21c] held through the wait (no blink)", lapsed, 0);
    }
    fake_ra_wait = 0; run_for(DVD_PHYS_RING_HOLD_S + 2);
    check("[21c] the wait over: cleared within the ring hold", core_busy, 0);
    fake_ra_busy = 0;

    printf("=== [21f] a short wait (the drive's normal pace) does not raise it ===\n");
    fake_disc_ready = 0; run_for(NOTICE_WINDOW_S);
    fake_disc_ready = 1; run_for(NOTICE_WINDOW_S);
    busy_sends = 0;
    fake_ra_busy = 1; fake_ra_wait = 200; run_for(30);
    check("[21f] 200 ms waits: never busy", busy_sends, 0);
    fake_ra_busy = 0; fake_ra_wait = 0;

    printf("=== [21i] the user's file playing: a slow new disc is not \"busy\" ===\n");
    fake_disc_ready = 0; run_for(NOTICE_WINDOW_S);
    dvd_phys_note_mount("/media/fat/games/DVD/film.mpg", 0);
    busy_sends = 0;
    fake_probe_ms = 2500; fake_disc_busy = 1; run_for(60);
    check("[21i] slow scans over the user's file: never busy", busy_sends, 0);
    fake_probe_ms = 0; fake_disc_busy = 0;
    dvd_phys_note_mount("", 0);
    run_for(NOTICE_WINDOW_S);

    printf("=== [21d] long after the insertion, a slow drive is not \"busy\" ===\n");
    fake_disc_ready = 0; fake_disc_busy = 1; run_for(DVD_PHYS_INSERT_WINDOW_S + 5);
    busy_sends = 0;
    fake_probe_ms = 2500; run_for(30);
    check("[21d] slow scans past the window: never busy", busy_sends, 0);
    fake_probe_ms = 0; fake_disc_busy = 0; fake_disc_ready = 1; run_for(NOTICE_WINDOW_S);
    run_for(DVD_PHYS_INSERT_WINDOW_S);                        // mounted, long playing
    busy_sends = 0;
    fake_ra_busy = 1; fake_ra_wait = 3000; run_for(30);       // a scratch mid-film
    check("[21d] a ring wait past the window: never busy", busy_sends, 0);
    fake_ra_busy = 0; fake_ra_wait = 0; run_for(NOTICE_WINDOW_S);

    // ---------------------------------------------------------------- [22]
    // HW-found 2026-12-12: a CD-i film swapped for an audio CD. No scan saw the tray
    // open (the read-ahead skip, then the NOT READY hold), every scan saw "disc OK",
    // and the ring went on playing the film off the new disc's sectors. The kernel's
    // media-change flag says the disc is not the one we mounted.
    printf("=== [22] a disc swapped unseen is a removal (CDROM_MEDIA_CHANGED) ===\n");
    fake_disc_ready = 0; run_for(NOTICE_WINDOW_S);
    reset_counters();
    fake_media_changed = 1;                                   // the insertion sets it...
    fake_disc_ready = 1; run_for(4 * NOTICE_WINDOW_S);        // ...mounted, and kept
    check("[22b] the insertion's own flag: no teardown", reset_asserts, 0);
    check("[22b] ...mounted once", mount_calls, 1);
    // [22c] the HW loop: the flag set again with the SAME disc in (an audio CD,
    // after every mount) must not tear it down.
    reset_counters();
    for (int i = 0; i < 4; i++) { fake_media_changed = 1; run_for(NOTICE_WINDOW_S); }
    check("[22c] flag set, same disc: never torn down", reset_asserts + vcd_close_calls, 0);
    check("[22c] ...never remounted", mount_calls, 0);
    // [22d] a swap while the TOC cannot be read yet is decided once it can
    fake_toc_fail = 1; fake_leadout = 123456; fake_media_changed = 1;
    run_for(3 * NOTICE_WINDOW_S);
    check("[22d] TOC unreadable: no verdict yet", reset_asserts, 0);
    fake_toc_fail = 0; run_for(NOTICE_WINDOW_S);
    check("[22d] ...readable, a different disc: torn down", reset_asserts > 0, 1);
    run_for(2 * NOTICE_WINDOW_S);                             // the new disc mounts
    reset_counters();
    fake_leadout = 222222;                                    // a different disc
    fake_media_changed = 1;                                   // swapped, tray never seen open
    run_for(NOTICE_WINDOW_S);
    check("[22] swapped: torn down", vcd_close_calls + (reset_asserts > 0), 2);
    run_for(2 * NOTICE_WINDOW_S);
    check("[22] ...and the new disc probed", probe_calls > 0, 1);
    check("[22] ...and mounted (unmount + mount)", mount_calls == 2 && !strcmp(last_mount, DVD_PHYS_SENTINEL), 1);
    reset_counters();
    run_for(3 * NOTICE_WINDOW_S);
    check("[22] ...once (no teardown loop)", reset_asserts + mount_calls, 0);

    // ---------------------------------------------------------------- [V1]
    printf("=== [V1] a DVD-VR recorder disc mounts through its own sentinel ===\n");
    // Eject what [18] left mounted, then present a disc that is not DVD-Video but
    // IS DVD-VR. The VCD and audio-CD probes must not run: a disc is one kind.
    fake_disc_ready = 0; run_for(NOTICE_WINDOW_S);
    reset_counters(); vr_probe_calls = 0; vr_close_calls = 0; label_reads = 0; label_at_mount[0] = 0;
    fake_disc_is_dvd = 0; fake_disc_is_vr = 1; fake_disc_ready = 1;
    run_for(NOTICE_WINDOW_S);
    check("[V1] the DVD-VR probe ran",               vr_probe_calls, 1);
    check("[V1] ...and only the DVD-Video one before it", probe_calls, 1);
    check("[V1] mounts",                             mount_calls, 1);
    if (strcmp(last_mount, DVD_PHYS_VR_SENTINEL)) {
        printf("  FAIL [V1] mounted %s, want the DVD-VR sentinel\n", last_mount); errs++;
    } else printf("  ok   [V1] mounted the DVD-VR sentinel\n");
    check("[V1] named \"DVD-VR disc in drive\" at the mount", !strcmp(label_at_mount, "DVD-VR disc in drive"), 1);
    check("[V1] no ISO9660 label read for a UDF-only disc", label_reads, 0);
    // ...and the sentinel is recognised as OURS: removing the disc tears it down.
    reset_counters();
    fake_disc_ready = 0; run_for(NOTICE_WINDOW_S);
    check("[V1] removing it unmounts",               mount_calls, 1);
    check("[V1] ...and resets to idle",              reset_asserts, 1);
    check("[V1] ...and releases the VR source",      vr_close_calls >= 1, 1);

    printf("=== [V2] a DVD-Video disc never pays for the DVD-VR probe ===\n");
    reset_counters(); vr_probe_calls = 0;
    fake_disc_is_dvd = 1; fake_disc_is_vr = 1; fake_disc_ready = 1;
    run_for(NOTICE_WINDOW_S);
    check("[V2] DVD-VR probe skipped",               vr_probe_calls, 0);
    if (strcmp(last_mount, DVD_PHYS_SENTINEL)) {
        printf("  FAIL [V2] mounted %s, want the DVD-Video sentinel\n", last_mount); errs++;
    } else printf("  ok   [V2] mounted the DVD-Video sentinel\n");
    fake_disc_is_vr = 0;

    printf("\n=== dvd_phys tests: %d error(s) ===\n", errs);
    if (errs) { printf("FAILED\n"); return 1; }
    printf("PASS\n");
    return 0;
}

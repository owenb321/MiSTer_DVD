/* rd_uvts.h -- VIDEO_TS read from UDF (docs/firmware_model.md 4q, phase 6 job 3).
 *
 * For an image with no ISO9660 file system, or one whose ISO9660 leaves VIDEO_TS out. The
 * mount's walk (rd_mount.h) reads an ISO9660 directory record by record, in name order, which
 * that format guarantees. UDF guarantees no order, so the names are first sorted into a table
 * of the places the format has for a file, and then each file is opened in that order and
 * given to the same tables the walk fills. From there the mount is the same code.
 *
 * DVD-Video wants every file in one piece. A title VOB in several is taken piece by piece
 * (the pump holds 15 for the playing set); anything else in several, or a file that cannot be
 * read, is left out and raises the firmware fault (W_FAULT).
 */
#pragma once
#define VT_NAMES 1200u                         /* 12 a set; set 0 is VIDEO_TS.* */
enum { VT_BUP, VT_IFO, VT_MENU, VT_PART1 };    /* the order rd_mount.h needs: titles last */
static FW_XDATA uint32_t xd_vt[VT_NAMES];      /* 1 + the ICB of the file with that name */

/* one piece of a file: set (0 = VIDEO_TS), what it is, where; bytes: the file's, first piece only */
FW_XMEM static void vt_put(uint32_t set, uint32_t what, uint32_t lba, uint32_t blocks, uint32_t bytes);

/* The open directory is VIDEO_TS: 1 when it has a DVD-Video disc's files */
FW_XMEM static int vt_walk(void)
{
    char n[12];
    uint32_t p = 0, len, icb, i, j, any = 0;
    for (i = 0; i < VT_NAMES; i++) xd_vt[i] = 0;
    while (uv_fid(&p, n, &len, &icb)) {
        uint32_t set = 0, part = 0, what, e = C4(0, n[9], n[10], n[11]);
        if (len != 12u || n[8] != '.' || icb == UDF_HOLE) continue;
        if (n[0] == 'V' && n[1] == 'T' && n[2] == 'S' && n[3] == '_' && n[6] == '_') {
            uint32_t a = (uint8_t)(n[4] - '0'), b = (uint8_t)(n[5] - '0');
            part = (uint8_t)(n[7] - '0');
            if (a > 9u || b > 9u || part > 9u) continue;
            set = a * 10u + b;
            if (!set) continue;
        } else if (!(n[0] == 'V' && n[1] == 'I' && n[2] == 'D' && n[3] == 'E' &&
                     n[4] == 'O' && n[5] == '_' && n[6] == 'T' && n[7] == 'S')) continue;
        if (e == C4(0,'V','O','B')) what = VT_MENU + part;
        else if (part) continue;
        else if (e == C4(0,'I','F','O')) what = VT_IFO;
        else if (e == C4(0,'B','U','P')) what = VT_BUP;
        else continue;
        xd_vt[set * 12u + what] = icb + 1u; any = 1;
    }
    if (uv.why != UE_NONE || !any) return 0;
    for (i = 0; i < 100u; i++)
        for (j = 0; j < 12u; j++) {
            uint32_t k, at = xd_vt[i * 12u + j];
            if (!at) continue;
            k = (uint32_t)uv_open(at - 1u);
            if (k && !uv.size_hi && !uv.size) continue;                     /* empty: as if absent */
            if (!k || uv.size_hi || uv.inl || !uv.nfx) { uv_w(W_FAULT, 1u); continue; }
            for (k = 0; k < uv.nfx; k++) {
                if (xd_fx[k].lba == UDF_HOLE || (k && j < VT_PART1)) { uv_w(W_FAULT, 1u); break; }
                vt_put(i, j, xd_fx[k].lba, xd_fx[k].n, k ? 0u : uv.size);
            }
            uv_poll();
        }
    return 1;
}

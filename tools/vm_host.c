/* vm_host.c -- the firmware's DVD VM (dvd/fw/vm.h) as a native library, for
 * tools/nav_shell.py (docs/firmware_model.md 4m "Verification"). The wrapper is the
 * caller's: every port access goes out through the callbacks, in order. Built on demand by
 * tools/vm_host.py; a mutation arm compiles a mutated copy of vm.h (-DVM_H=...). */
#include <stdint.h>
#define VM_HOST 1
static uint32_t (*h_in)(uint32_t), (*h_pm)(uint32_t), (*h_cmd)(uint32_t), (*h_ev)(void);
static void (*h_out)(uint32_t, uint32_t), (*h_park)(uint32_t), (*h_gprm)(uint32_t, uint32_t);
static uint32_t h_yield;                      /* yield after this many commands (0: never) */
static uint32_t h_n;
#define VI(k)       h_in(k)
#define VPM(k)      h_pm(k)
#define VCMD(k)     h_cmd(k)
#define VEV         h_ev()
#define VO(k, v)    h_out((k), (uint32_t)(v) & 0xFFFFu)
#define VPARK(m)    h_park(m)
#define VCLAIM()    h_park(2)
#define VGPRM(k, v) h_gprm((k), (v))
#define FW_CYCLES   0u
#define VM_SPENT(t) ((void)(t), h_yield && h_n++ >= h_yield)   /* h_n: commands this pass */
#ifndef VM_H
#define VM_H "../dvd/fw/vm.h"
#endif
#include VM_H

void vmh_bind(void *in, void *pm, void *cmd, void *ev, void *out, void *park, void *gprm, uint32_t y)
{
    h_in = in; h_pm = pm; h_cmd = cmd; h_ev = ev; h_out = out; h_park = park; h_gprm = gprm;
    h_yield = y;
}
void vmh_pass(void) { h_n = 0; vm_pass(); }
vm_t *vmh_state(void) { return &vm; }

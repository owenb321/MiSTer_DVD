# dvd/fw -- the player firmware (docs/firmware_model.md). Built in the pinned image:
# tools/fw_build.sh. Outputs land beside the sources; *.hex is what the RTL loads.
CROSS   ?= riscv64-unknown-elf-
CC       = $(CROSS)gcc
OBJCOPY  = $(CROSS)objcopy
OBJDUMP  = $(CROSS)objdump
# tools/fw_build.sh passes the repository root, so a copied source dir (FW_DIR, the
# mutation arms) still finds tools/fw_mif.py
ROOT    ?= ../..
FW_MIF   = python3 $(ROOT)/tools/fw_mif.py
ARCH     = -march=rv32im -mabi=ilp32
# no jump or lookup tables from a switch: gcc puts them in .rodata, which is TCM, while the
# code that uses them is mostly in XMEM, where the room is (docs/firmware_model.md 4m)
# -fno-move-loop-invariants: 740 bytes of XMEM and 112 of TCM smaller (2026-12-28, the VCD subtitles
# did not fit without it); the loops that matter are timed by the run_fw_* gates
CFLAGS   = $(ARCH) -Os -fno-move-loop-invariants -ffreestanding -fno-builtin -nostdlib -Wall -Wextra -Werror \
           -ffunction-sections -fdata-sections -fno-jump-tables -fno-tree-switch-conversion -std=c11
# HANG=<n>: a test image that stops on the A-B Repeat key (player.c). Never committed
HANG    ?=
COMMA   := ,
CFLAGS  += $(if $(HANG),-DHANG_TEST=$(HANG))
STACKCHK = $(if $(HANG),true,python3) $(ROOT)/tools/check_fw_stack.py
LDFLAGS  = $(ARCH) -nostdlib -nostartfiles $(if $(HANG),-Wl$(COMMA)--defsym$(COMMA)STACK_MIN=560) -Wl,--gc-sections,-T,link.ld,--build-id=none,--no-warn-rwx-segments -lgcc
# a bench image's .bss may start right after its code (link.ld); fw_sys_tb.sv sets TCM_RO 0
LOWBSS   = -Wl,--defsym,BSS_MIN=0

.PRECIOUS: %.elf %.bin

# the image synthesis puts in the TCM (dvd/fw_cpu_sys.sv's ram_init_file): the player
# firmware. 4096 words = the 16 KiB TCM.
TCM_IMAGE ?= player

all: selftest.hex selftest.host.trace bench_pgc.hex bench_pgc.host bench_pgc_x.hex player.hex player_b1000.hex player_ov.hex tcm.mif xmem.mif xmem2.mif test

tcm.mif: $(TCM_IMAGE).hex $(ROOT)/tools/fw_mif.py
	$(FW_MIF) $< $@ --words 4096

# the power-up contents of spu_decode's spubuf and of its bitmap (their ram_init_file): the
# same image's .xtext, padded to 80 KiB, the last word balancing the sum (dvd/fw_xmem.sv)
xmem.mif: $(TCM_IMAGE).xhex $(ROOT)/tools/fw_mif.py
	$(FW_MIF) $< $@ --xmem
xmem2.mif: $(TCM_IMAGE).xhex $(ROOT)/tools/fw_mif.py
	$(FW_MIF) $< $@ --xmem2

%.elf: start.S %.c mmio.h io.h xform.h scrub.h linrate.h dpad.h seek.h trick.h toc.h ab.h rd.h rd_mount.h rd_walk.h rd_look.h rd_pgc.h rd_vtsi.h rd_jump.h rd_sel.h rd_tmap.h coro.h rd_udf.h rd_uvts.h rd_vr.h rd_flat.h rd_vcd.h pbc.h pbsub.h vm.h vm_map.h hli.h ov.h hud.h cdtext.h logo.h pal.h xmem.h xdata.h link.ld Makefile
	$(CC) $(CFLAGS) -o $@ start.S $*.c $(if $(filter player,$*),,$(LOWBSS)) $(LDFLAGS) -Wl,-Map,$*.map
	$(OBJDUMP) -d $@ > $*.lst
	case $* in player) $(STACKCHK) $*.lst $*.map;; esac

# the bench image: the player with every scrub and D-pad time constant divided by
# 1000, so a differential bench can run whole holds against dvd/scrub_ctrl.sv
# (bench/dvd/fw_scrub_tb.sv), and trick play's by 100 (bench/dvd/fw_trick_tb.sv: at 1/1000
# its 250 ms go would be 6,750 cycles, about one firmware pass, so go pulses would merge)
player_b1000.elf: start.S player.c mmio.h io.h xform.h scrub.h linrate.h dpad.h seek.h trick.h toc.h ab.h rd.h rd_mount.h rd_walk.h rd_look.h rd_pgc.h rd_vtsi.h rd_jump.h rd_sel.h rd_tmap.h coro.h rd_udf.h rd_uvts.h rd_vr.h rd_flat.h rd_vcd.h pbc.h pbsub.h vm.h vm_map.h hli.h ov.h hud.h cdtext.h logo.h pal.h xmem.h xdata.h link.ld Makefile
	$(CC) $(CFLAGS) -DSCRUB_SCALE=1000u -DTRICK_SCALE=100u -DHLI_FALLBACK=270000u -DHLI_FLASH=160000u -o $@ start.S player.c $(LDFLAGS) -Wl,-Map,player_b1000.map
	$(OBJDUMP) -d $@ > player_b1000.lst
	$(STACKCHK) player_b1000.lst player_b1000.map

# the overlays' bench image (bench/dvd/fw_ov_tb.sv): the popup's 2.5 s by ~200, the scrub's
# constants by only 100. At 1000 a scrub tick lands in every pass, which no real pass sees,
# and the overlays (which give way to a long pass) starve
player_ov.elf: start.S player.c mmio.h io.h xform.h scrub.h linrate.h dpad.h seek.h trick.h toc.h ab.h rd.h rd_mount.h rd_walk.h rd_look.h rd_pgc.h rd_vtsi.h rd_jump.h rd_sel.h rd_tmap.h coro.h rd_udf.h rd_uvts.h rd_vr.h rd_flat.h rd_vcd.h pbc.h pbsub.h vm.h vm_map.h hli.h ov.h hud.h cdtext.h logo.h pal.h xmem.h xdata.h link.ld Makefile
	$(CC) $(CFLAGS) -DSCRUB_SCALE=100u -DTRICK_SCALE=100u -DOV_POP=350000u -DLG_DLY=400000u -DPB_TICK=8000u -DTXT_HOLD=900000u -DTXT_STEP=300000u \
	    -o $@ start.S player.c $(LDFLAGS) -Wl,-Map,player_ov.map
	$(OBJDUMP) -d $@ > player_ov.lst
	$(STACKCHK) player_ov.lst player_ov.map

# the bench image: bench_pgc with its parser in XMEM (run_fw_cpu.sh [xmem])
bench_pgc_x.elf: start.S bench_pgc.c mmio.h xmem.h xdata.h link.ld Makefile
	$(CC) $(CFLAGS) -DPGC_XMEM -o $@ start.S bench_pgc.c $(LOWBSS) $(LDFLAGS) -Wl,-Map,bench_pgc_x.map
	$(OBJDUMP) -d $@ > bench_pgc_x.lst

# one 32-bit word per line, little-endian, for $readmemh. The TCM image leaves .xtext out
# (it sits 1 GiB up); %.xhex is .xtext alone, padded and balanced (tools/fw_mif.py --xhex)
WORDS = python3 -c "import sys;b=open(sys.argv[1],'rb').read();b+=b'\0'*(-len(b)%4);sys.stdout.write(''.join('%08x\n'%int.from_bytes(b[i:i+4],'little') for i in range(0,len(b),4)))"
%.hex: %.elf
	$(OBJCOPY) -O binary -R .xtext $< $*.bin
	$(WORDS) $*.bin > $@
	$(OBJCOPY) -O binary -j .xtext $< $*.xbin
	$(FW_MIF) $*.xbin $*.xhex --xhex
%.xhex: %.hex ;

# the host's expected trace (native gcc; runs in the image too)
%.host.trace: %.host
	./$*.host > $@

# a host binary that takes its input file (bench_pgc: the IFO), for disc-dependent traces
%.host: %.c mmio.h
	gcc -DFW_HOST -O1 -std=c11 -Wall -o $@ $*.c

# host tests of the pure functions (xform.h)
test: test_xform.c xform.h
	gcc -O1 -std=c11 -Wall -Wextra -Werror -o test_xform test_xform.c && ./test_xform

clean:
	rm -f *.elf *.bin *.xbin *.xhex *.hex *.map *.lst *.host *.host.trace test_xform

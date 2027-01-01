# dvd/fw -- the player firmware (docs/firmware_model.md). Built in the pinned image:
# tools/fw_build.sh. Outputs land beside the sources; *.hex is what the RTL loads.
CROSS   ?= riscv64-unknown-elf-
CC       = $(CROSS)gcc
OBJCOPY  = $(CROSS)objcopy
OBJDUMP  = $(CROSS)objdump
ARCH     = -march=rv32im -mabi=ilp32
CFLAGS   = $(ARCH) -Os -ffreestanding -fno-builtin -nostdlib -Wall -Wextra -Werror \
           -ffunction-sections -fdata-sections -std=c11
LDFLAGS  = $(ARCH) -nostdlib -nostartfiles -Wl,--gc-sections,-T,link.ld,--build-id=none,--no-warn-rwx-segments -lgcc

.PRECIOUS: %.elf %.bin

# the image synthesis puts in the TCM (dvd/fw_cpu_sys.sv's ram_init_file): the player
# firmware. 4096 words = the 16 KiB TCM.
TCM_IMAGE ?= player

all: selftest.hex selftest.host.trace bench_pgc.hex bench_pgc.host player.hex player_b1000.hex tcm.mif test

tcm.mif: $(TCM_IMAGE).hex ../../tools/fw_mif.py
	python3 ../../tools/fw_mif.py $< $@ --words 4096

%.elf: start.S %.c mmio.h io.h xform.h scrub.h linrate.h dpad.h seek.h trick.h toc.h ab.h link.ld
	$(CC) $(CFLAGS) -o $@ start.S $*.c $(LDFLAGS) -Wl,-Map,$*.map
	$(OBJDUMP) -d $@ > $*.lst

# the bench image: the player with every scrub and D-pad time constant divided by
# 1000, so a differential bench can run whole holds against dvd/scrub_ctrl.sv
# (bench/dvd/fw_scrub_tb.sv), and trick play's by 100 (bench/dvd/fw_trick_tb.sv: at 1/1000
# its 250 ms go would be 6,750 cycles, about one firmware pass, so go pulses would merge)
player_b1000.elf: start.S player.c mmio.h io.h xform.h scrub.h linrate.h dpad.h seek.h trick.h toc.h ab.h link.ld
	$(CC) $(CFLAGS) -DSCRUB_SCALE=1000u -DTRICK_SCALE=100u -o $@ start.S player.c $(LDFLAGS) -Wl,-Map,player_b1000.map
	$(OBJDUMP) -d $@ > player_b1000.lst

# one 32-bit word per line, little-endian, for $readmemh
%.hex: %.elf
	$(OBJCOPY) -O binary $< $*.bin
	python3 -c "import sys;b=open('$*.bin','rb').read();b+=b'\0'*(-len(b)%4);sys.stdout.write(''.join('%08x\n'%int.from_bytes(b[i:i+4],'little') for i in range(0,len(b),4)))" > $@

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
	rm -f *.elf *.bin *.hex *.map *.lst *.host *.host.trace test_xform

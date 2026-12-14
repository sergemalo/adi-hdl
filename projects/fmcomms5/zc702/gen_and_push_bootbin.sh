mv BOOT.BIN BOOT.BIN.old
cp fmcomms5_zc702.runs/impl_1/system_top.bit .
bootgen -arch zynq -image zynq.bif -o BOOT.BIN -w
scp BOOT.BIN root@192.168.20.101:/boot/BOOT.BIN
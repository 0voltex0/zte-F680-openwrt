




```sh
chmod 700 /tmp/e2631-nand-audit
/tmp/e2631-nand-audit --scan
```






   ```sh
   e2631-nand-audit --backup 0x04040000 > /tmp/userdata-04040000.raw
   e2631-nand-audit --repair 0x04040000 /tmp/userdata-04040000.raw
   ```





```sh
/tmp/e2631-nand-audit --backup 0x04040000 > /tmp/block-before.raw
```



```sh
node tools/e2631-nand-recovery-plan.mjs 0x04040000 known-good-before.raw block-before.raw
```

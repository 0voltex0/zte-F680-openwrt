@@ -0,0 +1,56 @@
// Verify the F680 RAM-boot uImage independently of the image build rule.
//
//   node host/verify_ramboot.mjs <initramfs.uImage>
import fs from 'node:fs';
import zlib from 'node:zlib';

const file = process.argv[2];
if (!file || !fs.existsSync(file)) {
  console.error('usage: verify_ramboot.mjs <initramfs.uImage>');
  process.exit(2);
}

const image = fs.readFileSync(file);
if (image.length < 64) {
  console.error('invalid uImage: file is shorter than its 64-byte header');
  process.exit(1);
}
const header = image.subarray(0, 64);
const dataSize = header.readUInt32BE(12);
const load = header.readUInt32BE(16);
const entry = header.readUInt32BE(20);
const data = image.subarray(64, 64 + dataSize);
const crc = (bytes) => zlib.crc32(bytes) >>> 0;
const headerForCrc = Buffer.from(header);
headerForCrc.writeUInt32BE(0, 4);
const headerCrc = crc(headerForCrc);
let failed = false;
const check = (name, condition, detail = '') => {
  console.log(`${condition ? 'PASS' : 'FAIL'}  ${name}${detail ? `  ${detail}` : ''}`);
  if (!condition) failed = true;
};

check('legacy uImage header', header.length === 64 && header.readUInt32BE(0) === 0x27051956);
check('uImage payload fits file', dataSize > 0 && 64 + dataSize <= image.length);
check('uImage header CRC', headerCrc === header.readUInt32BE(4));
check('uImage payload CRC', crc(data) === header.readUInt32BE(24));
check('Linux ARM kernel, uncompressed wrapper', header[28] === 5 && header[29] === 2
  && header[30] === 2 && header[31] === 0);
check('load and entry are within verified 128 MiB RAM',
  load === 0x40008000 && entry === 0x40008000,
  `load=0x${load.toString(16)} entry=0x${entry.toString(16)}`);
check('loaded image ends before the TFTP source at 0x43000000',
  load + dataSize <= 0x43000000,
  `end=0x${(load + dataSize).toString(16)}`);
check('zImage header is present', data.length >= 0x28 && data.readUInt32LE(0x24) === 0x016f2818);

let dtbOffset = -1;
for (let i = Math.max(0, data.length - 0x80000) & ~3; i + 8 <= data.length; i += 4) {
  if (data.readUInt32BE(i) === 0xd00dfeed && i + data.readUInt32BE(i + 4) === data.length) {
    dtbOffset = i;
    break;
  }
}
check('matching device tree is appended to the RAM-boot image', dtbOffset >= 0);

if (failed) process.exit(1);

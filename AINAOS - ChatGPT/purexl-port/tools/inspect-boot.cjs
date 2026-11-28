// Read-only Android boot v0 inspector. Writes only into a NEW output directory.
const fs = require('fs');
const path = require('path');
const zlib = require('zlib');
const crypto = require('crypto');
const [input, output] = process.argv.slice(2);
if (!input || !output) throw Error('Usage: node inspect-boot.cjs INPUT_BOOT OUTPUT_DIRECTORY');
if (fs.existsSync(output)) throw Error('Output directory already exists');
const data = fs.readFileSync(input);
if (data.subarray(0, 8).toString() !== 'ANDROID!') throw Error('Not an Android boot image');
const u32 = off => data.readUInt32LE(off);
const page = u32(36);
if (![2048,4096,8192,16384].includes(page)) throw Error('Unsupported page size');
if (u32(40) !== 0) throw Error('Expected legacy boot header with zero dt_size/version field');
const align = n => Math.ceil(n / page) * page;
const ks = u32(8), rs = u32(16);
const ro = page + align(ks);
if (!ks || !rs || ro + rs > data.length) throw Error('Invalid component bounds');
const sha = b => crypto.createHash('sha256').update(b).digest('hex');
function payload(b) {
  if (b.length >= 512 && b.readUInt32LE(0) === 0x58881688) {
    const size = b.readUInt32LE(4);
    if (size > b.length - 512) throw Error('Invalid MTK wrapper length');
    return {bytes:b.subarray(512,512+size), mtkWrapped:true};
  }
  return {bytes:b,mtkWrapped:false};
}
const kernel = payload(data.subarray(page,page+ks));
const ramdisk = payload(data.subarray(ro,ro+rs));
function unpack(b) {
  if(b[0]!==31 || b[1]!==139)return b;
  // Image.gz-dtb has a DTB after the gzip stream: gunzipSync rejects that tail.
  if(b[2]!==8 || (b[3]&0xe0))throw Error('Invalid gzip header');
  let off=10;
  if(b[3]&4){off+=2+b.readUInt16LE(off);}
  for(const flag of [8,16])if(b[3]&flag){while(off<b.length&&b[off++]!==0){} }
  if(b[3]&2)off+=2;
  const result=zlib.inflateRawSync(b.subarray(off),{info:true,maxOutputLength:256*1024*1024});
  const trailer=off+result.engine.bytesWritten;
  if(trailer+8>b.length || b.readUInt32LE(trailer+4)!==result.buffer.length)throw Error('Invalid gzip trailer size');
  let crc=0xffffffff;
  for(const byte of result.buffer){crc^=byte;for(let bit=0;bit<8;bit++)crc=(crc>>>1)^((crc&1)?0xedb88320:0);}
  if(((crc^0xffffffff)>>>0)!==b.readUInt32LE(trailer))throw Error('Gzip checksum mismatch');
  return result.buffer;
}
const k = unpack(kernel.bytes), r = unpack(ramdisk.bytes);
const report = {
  input:path.basename(input),sha256:sha(data),size:data.length,
  header:{kernelSize:ks,ramdiskSize:rs,pageSize:page,kernelAddress:u32(12),ramdiskAddress:u32(20),secondAddress:u32(28),tagsAddress:u32(32),cmdline:data.subarray(64,576).toString().split('\0')[0]},
  kernel:{sha256:sha(kernel.bytes),mtkWrapped:kernel.mtkWrapped,strings:[]},
  ramdisk:{mtkWrapped:ramdisk.mtkWrapped,files:[]}, warnings:[]
};
const strings=k.toString('latin1').match(/[\x20-\x7e]{8,}/g)||[];
report.kernel.strings=[...new Set([/Linux version /,/gn_smd_s6e3ha0/,/synaptics_dsx/,/fpc1020/,/r63419/].flatMap(re=>strings.filter(s=>re.test(s)).slice(0,4)))];
const extracts = [];
let pos=0, trailer=false;
while(pos+110<=r.length) {
  const magic=r.subarray(pos,pos+6).toString();
  if(!['070701','070702'].includes(magic)) throw Error('Unsupported or corrupt CPIO at '+pos);
  const field=i=>parseInt(r.subarray(pos+6+8*i,pos+14+8*i).toString(),16);
  const mode=field(1),size=field(6),ns=field(11);
  if(!Number.isFinite(size)||!ns||pos+110+ns>r.length) throw Error('Invalid CPIO header');
  const name=r.subarray(pos+110,pos+110+ns-1).toString();
  const start=Math.ceil((pos+110+ns)/4)*4;
  if(start+size>r.length) throw Error('CPIO payload out of bounds');
  if(name==='TRAILER!!!'){trailer=true;break;}
  report.ramdisk.files.push({name,size,mode:mode.toString(8)});
  const clean=name.replace(/^\.\//,'');
  // Never extract executable files, symlinks, nested paths or personal data.
  if((mode & 0xf000)===0x8000 && /^(?:init[\w.-]*\.rc|ueventd[\w.-]*\.rc|fstab[\w.-]*|default\.prop)$/.test(clean)) extracts.push([clean,r.subarray(start,start+size)]);
  pos=Math.ceil((start+size)/4)*4;
}
if(!trailer) throw Error('CPIO trailer not found');
const marker=k.indexOf(Buffer.from('IKCFG_ST'));
let config;
if(marker>=0){const end=k.indexOf(Buffer.from('IKCFG_ED'),marker+8);if(end>marker){try{config=zlib.gunzipSync(k.subarray(marker+8,end));}catch(e){report.warnings.push('Embedded config decode failed: '+e.message);}}}
report.kernel.embeddedConfig=!!config;
fs.mkdirSync(output,{recursive:true});
fs.mkdirSync(path.join(output,'ramdisk-reference'));
fs.writeFileSync(path.join(output,'kernel-payload.bin'),kernel.bytes);
for(const [name,b] of extracts)fs.writeFileSync(path.join(output,'ramdisk-reference',name),b);
if(config)fs.writeFileSync(path.join(output,'kernel.config'),config);
fs.writeFileSync(path.join(output,'report.json'),JSON.stringify(report,null,2)+'\n');
console.log(JSON.stringify({output,sha256:report.sha256,header:report.header,kernel:report.kernel,ramdiskFiles:report.ramdisk.files.length,extractedConfigs:extracts.length,warnings:report.warnings},null,2));

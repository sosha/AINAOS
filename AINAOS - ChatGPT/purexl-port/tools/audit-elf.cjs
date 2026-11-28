const fs=require('fs'),path=require('path');
const root=path.resolve(process.argv[2]),output=process.argv[3];
if(!output)throw Error('Usage: node audit-elf.cjs SYSTEM_DIRECTORY REPORT.json');
function elf(file){
 const b=fs.readFileSync(file);if(b.length<64||b.subarray(0,4).toString('hex')!=='7f454c46')return null;
 if(b[5]!==1)throw Error('Unsupported endian: '+file);
 const wide=b[4]===2;if(!wide&&b[4]!==1)throw Error('Bad ELF class');
 const u=(o,n=4)=>{if(o<0||o+n>b.length)throw Error('Out of bounds ELF');return n===8?Number(b.readBigUInt64LE(o)):n===2?b.readUInt16LE(o):b.readUInt32LE(o)};
 const so=u(wide?40:32,wide?8:4),sz=u(wide?58:46,2),count=u(wide?60:48,2);
 const sections=[];
 for(let i=0;i<count;i++){let o=so+i*sz;sections.push({type:u(o+4),offset:u(o+(wide?24:16),wide?8:4),size:u(o+(wide?32:20),wide?8:4),link:u(o+(wide?40:24)),entry:u(o+(wide?56:36),wide?8:4)});}
 const string=(s,n)=>{if(!s||n>=s.size)throw Error('Invalid string table');let p=s.offset+n,e=b.indexOf(0,p);if(e<0||e>=s.offset+s.size)throw Error('Unterminated ELF string');return b.subarray(p,e).toString()};
 const needed=[],undefinedSymbols=[],exports=[];let soname=null;
 for(const s of sections){
  if(s.type===6){for(let p=s.offset;p<s.offset+s.size;p+=wide?16:8){const tag=u(p,wide?8:4),v=u(p+(wide?8:4),wide?8:4);if(tag===0)break;if(tag===1)needed.push(string(sections[s.link],v));if(tag===14)soname=string(sections[s.link],v);}}
  if(s.type===11){if(!s.entry)throw Error('Bad symbol entry');for(let p=s.offset;p<s.offset+s.size;p+=s.entry){const name=u(p),info=b[p+(wide?4:12)],shndx=u(p+(wide?6:14),2);if(!name||![1,2].includes(info>>4))continue;const n=string(sections[s.link],name);if(shndx===0)undefinedSymbols.push({name:n,weak:(info>>4)===2});else exports.push(n);}}
 }
 return {path:path.relative(root,file).replaceAll('\\','/'),bits:wide?64:32,machine:u(18,2),soname,needed,undefinedSymbols,exports};
}
const files=[];function walk(d){for(const e of fs.readdirSync(d,{withFileTypes:true})){const f=path.join(d,e.name);if(e.isDirectory())walk(f);else if(e.isFile()){const x=elf(f);if(x)files.push(x);}}}walk(root);
const targets=files.filter(f=>/hwcomposer\.mt6795|gralloc\.mt6795|\/egl\/lib(EGL|GLES).*mtk|\/pvrsrvctl$/.test(f.path));
function resolve(name,bits){const lib=bits===64?'lib64':'lib';return files.find(f=>f.path===`vendor/${lib}/${name}`)||files.find(f=>f.path===`${lib}/${name}`);}
const audits=targets.map(t=>{const closure=new Map(),missing=new Set();function visit(f){if(closure.has(f.path))return;closure.set(f.path,f);for(const n of f.needed){const dep=resolve(n,f.bits);if(dep)visit(dep);else missing.add(n);}}visit(t);const provided=new Set([...closure.values()].flatMap(f=>f.exports));return {path:t.path,bits:t.bits,needed:t.needed,closure:[...closure.keys()],missingLibraries:[...missing],unresolvedStrongSymbolsInStockClosure:t.undefinedSymbols.filter(s=>!s.weak&&!provided.has(s.name)).map(s=>s.name),frameworkImports:t.undefinedSymbols.filter(s=>/^_Z/.test(s.name)).map(s=>s.name)};});
const report={scope:'Static stock ELF inventory. No Nougat binaries compared. dlopen, symbol versions, namespaces and runtime HAL structure compatibility not validated.',elfCount:files.length,targets:audits,files};
fs.writeFileSync(output,JSON.stringify(report,null,2)+'\n');
console.log(JSON.stringify({elfCount:files.length,targets:audits.map(({frameworkImports,...a})=>({...a,closureCount:a.closure.length,closure:undefined,cppImportCount:frameworkImports.length}))},null,2));

const fs=require('fs'),path=require('path');
const [input,out]=process.argv.slice(2);if(!input||!out)throw Error('Usage: node plan-graphics.cjs AUDIT.json NEW_OUTPUT_DIR');
if(fs.existsSync(out))throw Error('Output exists');
const r=JSON.parse(fs.readFileSync(input));
const platform=new Set('libEGL.so libGLES_trace.so libGLESv2.so libbacktrace.so libbinder.so libc.so libcrypto.so libcutils.so libdl.so libgccdemangle.so libgui.so libhardware.so libhardware_legacy.so libion.so liblog.so libm.so libnativehelper.so libnetutils.so libpcre.so libpng.so libselinux.so libstdc++.so libstlport.so libsync.so libui.so libunwind-ptrace.so libunwind.so libutils.so libwpa_client.so libz.so'.split(' '));
const paths=new Set(r.targets.flatMap(t=>t.closure));
const files=r.files.filter(f=>paths.has(f.path));
const plan=files.map(f=>({path:f.path,bits:f.bits,role:platform.has(path.posix.basename(f.path))?'build-from-target-source':'vendor-candidate-review',reason:platform.has(path.posix.basename(f.path))?'Platform name: use target build; module availability and ABI not yet verified.':'Hardware/extension library candidate; retention is provisional, not proof of compatibility.'}));
const roles=new Map(plan.map(f=>[f.path,f.role]));
const boundaries=[];
for(const f of files.filter(f=>roles.get(f.path)==='vendor-candidate-review')) {
 for(const s of f.undefinedSymbols.filter(s=>!s.weak)) {
  const providers=files.filter(p=>p.bits===f.bits&&p.exports.includes(s.name));
  const targetProviders=providers.filter(p=>roles.get(p.path)==='build-from-target-source');
  if(targetProviders.length)boundaries.push({consumer:f.path,symbol:s.name,stockPlatformProviders:targetProviders.map(p=>p.path),stockVendorProviders:providers.filter(p=>roles.get(p.path)!=='build-from-target-source').map(p=>p.path),status:'target-export-and-semantics-check-required'});
 }
}
fs.mkdirSync(out,{recursive:true});
fs.writeFileSync(path.join(out,'dependency-plan.json'),JSON.stringify({scope:'Proposed source/vendor split, not a runtime linker model or install list',files:plan,boundaries},null,2));
fs.writeFileSync(path.join(out,'vendor-candidates.txt'),'# REVIEW ONLY: do not feed directly to a ROM build. dlopen dependencies not covered.\n'+plan.filter(f=>f.role==='vendor-candidate-review').map(f=>f.path).join('\n')+'\n');
console.log(JSON.stringify({files:plan.length,vendorCandidates:plan.filter(f=>f.role==='vendor-candidate-review').length,sourceBuilt:plan.filter(f=>f.role==='build-from-target-source').length,boundaryImports:boundaries.length},null,2));

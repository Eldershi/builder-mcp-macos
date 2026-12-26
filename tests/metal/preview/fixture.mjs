import {readFileSync,writeFileSync,mkdirSync} from 'node:fs';
import {join} from 'node:path';
import {unzipSync} from 'fflate';
import {decodeStructure} from '../../../src/structure.js';
const [nbt,java,create,directory]=process.argv.slice(2);
const {blocks}=await decodeStructure(readFileSync(nbt),'nbt','frame');
const map={};
for (const {pos,state:{name}} of blocks) (map[name]??=[]).push(...pos);
mkdirSync(directory,{recursive:true});
writeFileSync(join(directory,'blocks.json'),JSON.stringify(map));
for(const [namespace,input] of [['create',create],['minecraft',java]]) {
  const paths=Object.keys(map).filter(n=>n.startsWith(namespace+':')).map(n=>'assets/'+namespace+'/textures/block/'+n.split(':')[1]+'.png');
  const textures=unzipSync(readFileSync(input),{filter:entry=>paths.includes(entry.name)});
  for(const path of paths) writeFileSync(join(directory,path.split('/').at(-1)),textures[path]);
}

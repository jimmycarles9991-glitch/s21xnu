"""Host regression for the scoped Metal registry compatibility helper (no hardware)."""
from pathlib import Path
import subprocess, tempfile
root=Path(__file__).resolve().parent
patch=(root.parent/'xnu/patches/0215-s21-poster-metal-properties.patch')
if not patch.exists():
 patch=root/'0215-s21-poster-metal-properties.patch'
added='\n'.join(line[1:] for line in patch.read_text().splitlines() if line.startswith('+') and not line.startswith('+++'))
helper=added.split('extern "C" void sweet_mali_log_str(const char *);\nstatic unsigned sweet_metal_property_lines;',1)[1].split('\n#endif\n\n#if defined(ARM64_BOARD_CONFIG_SWEET)',1)[0]
preamble=r'''
#include <cassert>
#include <cstdio>
#include <cstring>
#include <string>
#include <map>
#define CONFIG_MACF 1
static int mode=3, preview=0;
static bool preview_present=false;
static const char *name="AegirPoster";
static bool deny=false;
static unsigned logs=0, live=0;
static unsigned sweet_metal_property_lines;
static void sweet_mali_log_str(const char *s) { assert(strstr(s,"S21POSTER:")); logs++; }
static bool PE_parse_boot_argn(const char *key,int *v,size_t) {
 if (!strcmp(key,"sweetmetal")) {*v=mode; return true;}
 assert(!strcmp(key,"s21previewmetal"));
 if (!preview_present) return false;
 *v=preview; return true;
}
static void proc_selfname(char *p,int n) { snprintf(p,n,"%s",name); }
struct OSObject { virtual ~OSObject()=default; virtual void release(){delete this;} };
struct OSString:OSObject { std::string v; OSString(const char *s):v(s){live++;} ~OSString(){live--;} static OSString *withCString(const char *v){return new OSString(v);} };
struct OSSerialize {std::map<std::string,std::string> m;};
struct OSDictionary:OSObject {
 std::map<std::string,std::string> m;
 bool getObject(const char *k){return m.count(k);}
 bool setObject(const char *k,OSString *s){m[k]=s->v;return true;}
 bool serialize(OSSerialize *s){s->m=m;return true;}
};
struct IORegistryEntry {
 bool accel=true;
 std::map<std::string,std::string> m;
 bool metaCast(const char *n){return accel && !strcmp(n,"IOAcceleratorES");}
 OSDictionary *dictionaryWithProperties(){auto *d=new OSDictionary;d->m=m;return d;}
};
static int kauth_cred_get(){return 1;}
static bool mac_iokit_check_get_property(int,IORegistryEntry*,const char *k){return deny && !strcmp(k,"MetalPluginClassName");}
'''
main=r'''
int main(){
 IORegistryEntry e; char p[32]={}; OSSerialize s;
 for (const char *n: {"AegirPoster","PhotosPosterProv","GradientPosterEx","EmojiPosterExten","PhotosPosterProvider","GradientPosterExtension","EmojiPosterExtension"}) {
   name=n; assert(sweet_metal_poster_client(&e,p));
   OSObject *o=sweet_metal_copy_property(&e,"MetalPluginName"); assert(o); assert(static_cast<OSString*>(o)->v=="../../../../usr/bin/RedwoodMetal");o->release();
 }
 for(const char *n: {"mediaserverd","PosterBoard","SpringBoard","AegirPosterX","backboardd"}) {
  name=n; assert(!sweet_metal_poster_client(&e,p));assert(!sweet_metal_copy_property(&e,"MetalPluginName"));
 }
 name="PosterBoard";
 preview_present=true;
 for(int value:{0,2,-1}) {preview=value;assert(!sweet_metal_poster_client(&e,p));}
 preview=1;assert(sweet_metal_poster_client(&e,p));
 auto *preview_record=sweet_metal_copy_property(&e,"MetalPluginClassName");
 assert(preview_record);assert(static_cast<OSString*>(preview_record)->v=="RedwoodMetalDevice");preview_record->release();
 assert(sweet_metal_serialize_poster(&e,&s,p));assert(s.m.size()==2&&e.m.empty());
 for(const char *other: {"PosterBoardX","mediaserverd","SpringBoard","backboardd"}) {
  name=other;assert(!sweet_metal_poster_client(&e,p));
 }
 name="PosterBoard";e.accel=false;assert(!sweet_metal_poster_client(&e,p));e.accel=true;
 for(int incompatible:{0,1,2,4}){mode=incompatible;assert(!sweet_metal_poster_client(&e,p));}
 preview_present=false;mode=3;assert(!sweet_metal_poster_client(&e,p));
 name="AegirPoster"; for(int n:{0,1,2,4}){mode=n;assert(!sweet_metal_poster_client(&e,p));}
 mode=3;e.accel=false;assert(!sweet_metal_poster_client(&e,p));e.accel=true;
 assert(!sweet_metal_copy_property(&e,"NotAPluginKey"));
 e.m["Other"]="stays"; assert(sweet_metal_serialize_poster(&e,&s,name)); assert(s.m.size()==3&&e.m.size()==1);
 assert(s.m["MetalPluginClassName"]=="RedwoodMetalDevice");
 deny=true;assert(sweet_metal_serialize_poster(&e,&s,name));assert(!s.m.count("MetalPluginClassName"));
 deny=false;e.m["MetalPluginName"]="real";assert(sweet_metal_serialize_poster(&e,&s,name));assert(s.m["MetalPluginName"]=="real");
 for(int i=0;i<80;i++){auto *o=sweet_metal_copy_property(&e,"MetalPluginClassName");assert(o);o->release();}
 assert(logs==32&&live==0); puts("scoped Metal property regression passed");
}
'''
with tempfile.TemporaryDirectory() as temp:
 p=Path(temp)/'test.cpp';p.write_text(preamble+helper+main)
 subprocess.run(['c++','-std=c++17','-Wall','-Wextra','-Werror',str(p),'-o',str(p.with_suffix(''))],check=True)
 subprocess.run([str(p.with_suffix(''))],check=True)

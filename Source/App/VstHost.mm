// VstHost.mm
// Loading, running and showing the user's TB VST 2.4 plugins inside TB Drum
// Machine. Mac OS X 10.8.5 and later; manual retain/release.

#import <Cocoa/Cocoa.h>

#include "VstHost.h"
#include "AppCore.h"

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <map>

using namespace tbdm;

namespace
{
    bool* gDirty = 0;
    double gRate = 44100.0;

    struct Library
    {
        CFBundleRef bundle;
        VstPluginEntry entry;
    };
    std::map<std::string, Library> gLibraries;     // bundles stay loaded once opened

    // Plugin -> host
    VstIntPtr VST_CALL hostCallback (AEffect* e, VstInt32 opcode, VstInt32 index, VstIntPtr value, void* ptr, float opt)
    {
        (void) index; (void) value; (void) opt;
        switch (opcode)
        {
            case audioMasterVersion:            return 2400;
            case audioMasterAutomate:           if (gDirty) *gDirty = true; return 0;
            case audioMasterCurrentId:          return 0;
            case audioMasterIdle:               return 0;
            case audioMasterGetTime:            return 0;
            case audioMasterIOChanged:          return 1;
            case audioMasterGetSampleRate:      return (VstIntPtr) gRate;
            case audioMasterGetBlockSize:       return kMaxBlock;
            case audioMasterGetCurrentProcessLevel: return 0;
            case audioMasterGetVendorString:    if (ptr) std::strcpy ((char*) ptr, "TB"); return 1;
            case audioMasterGetProductString:   if (ptr) std::strcpy ((char*) ptr, "TB Drum Machine"); return 1;
            case audioMasterGetVendorVersion:   return 1;
            case audioMasterCanDo:              return 0;
            case audioMasterUpdateDisplay:      return 1;
            case audioMasterBeginEdit:          return 1;
            case audioMasterEndEdit:            if (gDirty) *gDirty = true; return 1;
            case audioMasterSizeWindow:
            {
                VstInsert* vi = e ? (VstInsert*) e->user : 0;
                if (vi && vi->window)
                {
                    NSWindow* w = (NSWindow*) vi->window;
                    [w setContentSize: NSMakeSize ((CGFloat) index, (CGFloat) value)];
                }
                return 1;
            }
            default:                            return 0;
        }
    }

    Library* openLibrary (const std::string& path)
    {
        std::map<std::string, Library>::iterator it = gLibraries.find (path);
        if (it != gLibraries.end()) return &it->second;
        CFURLRef url = CFURLCreateFromFileSystemRepresentation (0, (const UInt8*) path.c_str(), (CFIndex) path.size(), true);
        if (! url) return 0;
        CFBundleRef b = CFBundleCreate (0, url);
        CFRelease (url);
        if (! b) return 0;
        if (! CFBundleLoadExecutable (b)) { CFRelease (b); return 0; }
        VstPluginEntry entry = (VstPluginEntry) CFBundleGetFunctionPointerForName (b, CFSTR ("VSTPluginMain"));
        if (! entry) entry = (VstPluginEntry) CFBundleGetFunctionPointerForName (b, CFSTR ("main_macho"));
        if (! entry) { CFBundleUnloadExecutable (b); CFRelease (b); return 0; }
        Library lib = { b, entry };
        gLibraries[path] = lib;
        return &gLibraries[path];
    }

    bool startsWithTB (const std::string& s)
    {
        return s.size() > 2 && (s[0] == 'T' || s[0] == 't') && (s[1] == 'B' || s[1] == 'b');
    }

    void closeEffect (AEffect* fx)
    {
        if (! fx) return;
        fx->dispatcher (fx, effStopProcess, 0, 0, 0, 0.0f);
        fx->dispatcher (fx, effMainsChanged, 0, 0, 0, 0.0f);
        fx->dispatcher (fx, effClose, 0, 0, 0, 0.0f);
    }
}

void appSetHostDirtyFlag (bool* dirty) { gDirty = dirty; }

//==============================================================================
// Registry

int PluginRegistry::scan()
{
    plugins.clear();
    std::vector<std::string> dirs;
    const char* env = std::getenv ("TBDM_VST_PATH");
    if (env && *env) dirs.push_back (env);
    dirs.push_back ("/Library/Audio/Plug-Ins/VST");
    dirs.push_back (std::string ([NSHomeDirectory() UTF8String]) + "/Library/Audio/Plug-Ins/VST");
    NSFileManager* fm = [NSFileManager defaultManager];
    for (size_t d = 0; d < dirs.size(); ++d)
    {
        NSArray* items = [fm contentsOfDirectoryAtPath: [NSString stringWithUTF8String: dirs[d].c_str()] error: nil];
        NSArray* sorted = [items sortedArrayUsingSelector: @selector (localizedCaseInsensitiveCompare:)];
        for (NSUInteger i = 0; i < [sorted count]; ++i)
        {
            NSString* n = [sorted objectAtIndex: i];
            if (! [[[n pathExtension] lowercaseString] isEqualToString: @"vst"]) continue;
            const std::string file = [n UTF8String];
            if (! startsWithTB (file)) continue;                 // the user's own plugins only
            bool dup = false;
            for (size_t k = 0; k < plugins.size(); ++k) dup = dup || plugins[k].file == file;
            if (dup) continue;
            TBPluginInfo info;
            info.file = file;
            info.path = dirs[d] + "/" + file;
            info.name = [[n stringByDeletingPathExtension] UTF8String];
            info.numParams = 0;
            // open it once: effects only, stereo or mono in and out
            AEffect* fx = instantiate (info);
            if (! fx) continue;
            const bool synth = (fx->flags & effFlagsIsSynth) != 0 || fx->numInputs < 1 || fx->numOutputs < 1;
            info.numParams = fx->numParams;
            closeEffect (fx);
            if (synth) continue;
            plugins.push_back (info);
        }
    }
    return (int) plugins.size();
}

const TBPluginInfo* PluginRegistry::find (const char* file) const
{
    for (size_t i = 0; i < plugins.size(); ++i)
        if (plugins[i].file == file) return &plugins[i];
    return 0;
}

AEffect* PluginRegistry::instantiate (const TBPluginInfo& info)
{
    Library* lib = openLibrary (info.path);
    if (! lib) return 0;
    AEffect* fx = lib->entry (hostCallback);
    if (! fx || fx->magic != kEffectMagic || ! fx->processReplacing) return 0;
    fx->dispatcher (fx, effOpen, 0, 0, 0, 0.0f);
    return fx;
}

//==============================================================================
// One instance

VstInsert* VstInsert::create (PluginRegistry& reg, const char* file, double sampleRate)
{
    const TBPluginInfo* info = reg.find (file);
    if (! info) return 0;
    AEffect* fx = reg.instantiate (*info);
    if (! fx) return 0;
    VstInsert* v = new VstInsert();
    v->fx = fx;
    v->pluginFile = info->file;
    v->pluginName = info->name;
    fx->user = v;
    gRate = sampleRate;
    fx->dispatcher (fx, effSetSampleRate, 0, 0, 0, (float) sampleRate);
    fx->dispatcher (fx, effSetBlockSize, 0, kMaxBlock, 0, 0.0f);
    fx->dispatcher (fx, effMainsChanged, 0, 1, 0, 0.0f);
    fx->dispatcher (fx, effStartProcess, 0, 0, 0, 0.0f);
    return v;
}

VstInsert::~VstInsert()
{
    closeEditor();
    closeEffect (fx);
    fx = 0;
}

void VstInsert::process (float* L, float* R, int n)
{
    if (! fx || n <= 0) return;
    float* ins[2] = { L, R };
    float* outs[2] = { outL, outR };
    // the TB plugins are stereo; a mono one gets the left side
    fx->processReplacing (fx, ins, outs, n);
    if (fx->numOutputs >= 2)
    {
        std::memcpy (L, outL, sizeof (float) * (size_t) n);
        std::memcpy (R, outR, sizeof (float) * (size_t) n);
    }
    else
    {
        std::memcpy (L, outL, sizeof (float) * (size_t) n);
        std::memcpy (R, outL, sizeof (float) * (size_t) n);
    }
}

int VstInsert::latency() const
{
    if (! fx) return 0;
    const int d = fx->initialDelay;
    return d < 0 ? 0 : (d >= kMaxInsertLatency ? kMaxInsertLatency - 1 : d);
}

void VstInsert::setState (const InsertState& st)
{
    if (! fx) return;
    const int n = st.numParams < fx->numParams ? st.numParams : fx->numParams;
    for (int i = 0; i < n && i < kMaxInsertParams; ++i) fx->setParameter (fx, i, st.params[i]);
}

void VstInsert::getState (InsertState& st) const
{
    if (! fx) return;
    std::memset (st.plugin, 0, sizeof (st.plugin));
    std::strncpy (st.plugin, pluginFile.c_str(), sizeof (st.plugin) - 1);
    st.numParams = fx->numParams < kMaxInsertParams ? fx->numParams : kMaxInsertParams;
    for (int i = 0; i < st.numParams; ++i) st.params[i] = fx->getParameter (fx, i);
}

bool VstInsert::hasEditor() const { return fx && (fx->flags & effFlagsHasEditor); }

bool VstInsert::editorSize (int& w, int& h)
{
    if (! hasEditor()) return false;
    ERect* r = 0;
    fx->dispatcher (fx, effEditGetRect, 0, 0, &r, 0.0f);
    if (! r) return false;
    w = r->right - r->left;
    h = r->bottom - r->top;
    return w > 0 && h > 0;
}

bool VstInsert::openEditor (void* parent)
{
    if (! hasEditor() || ! parent) return false;
    if (editing) closeEditor();
    editing = fx->dispatcher (fx, effEditOpen, 0, 0, parent, 0.0f) != 0;
    return editing;
}

void VstInsert::closeEditor()
{
    if (! editing || ! fx) return;
    fx->dispatcher (fx, effEditClose, 0, 0, 0, 0.0f);
    editing = false;
}

//==============================================================================
// The app's inserts

namespace
{
    class Factory : public InsertFactory
    {
    public:
        explicit Factory (AppCore* c) : core (c) {}
        InsertFx* create (const InsertState& st, int, int, double rate)
        {
            VstInsert* v = VstInsert::create (*core->plugins, st.plugin, rate);
            if (v) v->setState (st);
            return v;
        }
        void destroy (InsertFx* f) { delete (VstInsert*) f; }
    private:
        AppCore* core;
    };
}

bool appLoadInsert (AppCore* c, int ch, int slot, const char* file)
{
    VstInsert* v = VstInsert::create (*c->plugins, file, c->engine.sampleRate());
    if (! v) return false;
    VstInsert* old = c->live[ch][slot];
    InsertState st;
    st.clear();
    v->getState (st);
    c->engine.lock();
    st.bypass = false;
    c->engine.song().inserts[ch][slot] = st;
    c->engine.setInsert (ch, slot, v);
    c->engine.unlock();
    c->live[ch][slot] = v;
    delete old;
    c->dirty = true;
    return true;
}

void appRemoveInsert (AppCore* c, int ch, int slot)
{
    VstInsert* old = c->live[ch][slot];
    c->engine.lock();
    c->engine.setInsert (ch, slot, 0);
    c->engine.song().inserts[ch][slot].clear();
    c->engine.unlock();
    c->live[ch][slot] = 0;
    delete old;
    c->dirty = true;
}

void appSyncInsertStates (AppCore* c)
{
    for (int ch = 0; ch < kInsertChannels; ++ch)
        for (int k = 0; k < kNumInsertSlots; ++k)
        {
            VstInsert* v = c->live[ch][k];
            if (! v) continue;
            InsertState st;
            st.clear();
            v->getState (st);
            c->engine.lock();
            st.bypass = c->engine.song().inserts[ch][k].bypass;
            c->engine.song().inserts[ch][k] = st;
            c->engine.unlock();
        }
}

void appRemoveAllInserts (AppCore* c)
{
    for (int ch = 0; ch < kInsertChannels; ++ch)
        for (int k = 0; k < kNumInsertSlots; ++k)
        {
            VstInsert* old = c->live[ch][k];
            if (! old) continue;
            c->engine.lock();
            c->engine.setInsert (ch, k, 0);
            c->engine.unlock();
            c->live[ch][k] = 0;
            delete old;
        }
}

void appRestoreInserts (AppCore* c)
{
    appRemoveAllInserts (c);
    for (int ch = 0; ch < kInsertChannels; ++ch)
        for (int k = 0; k < kNumInsertSlots; ++k)
        {
            const InsertState st = c->engine.song().inserts[ch][k];
            if (! st.plugin[0]) continue;
            // a plugin that isn't installed keeps its saved settings, so nothing is lost
            VstInsert* v = VstInsert::create (*c->plugins, st.plugin, c->engine.sampleRate());
            if (! v) continue;
            v->setState (st);
            c->engine.lock();
            c->engine.setInsert (ch, k, v);
            c->engine.unlock();
            c->live[ch][k] = v;
        }
}

InsertFactory* appInsertFactory (AppCore* c)
{
    static Factory* f = 0;
    if (! f) f = new Factory (c);
    return f;
}

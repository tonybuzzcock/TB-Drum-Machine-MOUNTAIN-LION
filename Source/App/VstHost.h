// VstHost.h
// TB Drum Machine hosts the user's own TB plugins (VST 2.4, 64-bit) on its
// channel and sidecar inserts. Only effects whose file names start with "TB"
// are listed; instruments (TB Synth) are left out.

#ifndef TBDM_VSTHOST_H
#define TBDM_VSTHOST_H

#include "../Engine/Engine.h"
#include "../Engine/Export.h"
#include "vst2_abi.h"

#include <string>
#include <vector>

struct AppCore;

struct TBPluginInfo
{
    std::string file;       // bundle file name, e.g. "TB Fooger Ring Mod.vst" (what sessions save)
    std::string path;       // full path
    std::string name;       // shown in menus, e.g. "TB Fooger Ring Mod"
    int numParams;
};

class PluginRegistry
{
public:
    // Looks in /Library/Audio/Plug-Ins/VST and ~/Library/Audio/Plug-Ins/VST (and
    // $TBDM_VST_PATH first, for tests); returns how many TB effects it found.
    int scan();
    const std::vector<TBPluginInfo>& list() const { return plugins; }
    const TBPluginInfo* find (const char* file) const;
    // A new, opened instance of the plugin (0 if it won't load)
    AEffect* instantiate (const TBPluginInfo& info);
private:
    std::vector<TBPluginInfo> plugins;
};

// One plugin instance on an insert slot
class VstInsert : public tbdm::InsertFx
{
public:
    static VstInsert* create (PluginRegistry& reg, const char* file, double sampleRate);
    ~VstInsert();

    void process (float* L, float* R, int n);
    int latency() const;

    void setState (const tbdm::InsertState& st);     // its settings from a saved slot
    void getState (tbdm::InsertState& st) const;     // its settings into a slot (plugin name too)

    // the plugin's own panel
    bool hasEditor() const;
    bool editorSize (int& w, int& h);
    bool openEditor (void* parentNSView);
    void closeEditor();
    bool editorOpen() const { return editing; }

    const std::string& file() const { return pluginFile; }
    const std::string& name() const { return pluginName; }
    AEffect* effect() const { return fx; }

    // editor window to resize when the plugin asks (set by the panel)
    void* window;

private:
    VstInsert() : window (0), fx (0), editing (false) {}
    AEffect* fx;
    bool editing;
    std::string pluginFile, pluginName;
    float outL[tbdm::kMaxBlock], outR[tbdm::kMaxBlock];
};

// The app's insert handling (all on the main thread)
bool appLoadInsert (AppCore* c, int ch, int slot, const char* file);   // replaces what's there
void appRemoveInsert (AppCore* c, int ch, int slot);
void appSyncInsertStates (AppCore* c);      // live settings -> song (before saving, exporting)
void appRestoreInserts (AppCore* c);         // song -> live instances (after opening a session)
void appRemoveAllInserts (AppCore* c);
tbdm::InsertFactory* appInsertFactory (AppCore* c);
void appSetHostDirtyFlag (bool* dirty);      // set when a plugin's knob is moved

#endif

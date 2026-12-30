// A visible input and a hidden, non-defaultable output on one 48 kHz clock.
// No microphone, speaker, system mix, file or network is opened by the plug-in.
#include <CoreAudio/AudioServerPlugIn.h>
#include <CoreFoundation/CFPlugInCOM.h>
#include <mach/mach_time.h>
#include <math.h>
#include <stdatomic.h>
#include <string.h>

enum {
    Plugin = kAudioObjectPlugInObject, Mic, MicStream, Feed, FeedStream,
    Rate = 48000, Period = 512, RingFrames = 16384
};

static AudioServerPlugInDriverInterface callbacks;
static AudioServerPlugInDriverInterface *driver = &callbacks;
static AudioServerPlugInHostRef host;
static atomic_uint references;
static atomic_uint running[Feed + 1];
static atomic_bool enabled[FeedStream + 1] = { [MicStream] = true, [FeedStream] = true };
static UInt64 anchor;
static double ticksPerFrame;

__attribute__((visibility("default")))
void *SpeechRelayFactory(CFAllocatorRef allocator, CFUUIDRef type) {
    if (!type || !CFEqual(type, kAudioServerPlugInTypeUUID)) return NULL;
    ++references;
    return &driver;
}

static ULONG retain(void *self) { return ++references; }
static ULONG release(void *self) { return --references; }

static HRESULT query(void *self, REFIID id, LPVOID *result) {
    if (!result) return E_POINTER;
    *result = NULL;
    CFUUIDRef type = CFUUIDCreateFromUUIDBytes(NULL, id);
    bool supported = CFEqual(type, IUnknownUUID) || CFEqual(type, kAudioServerPlugInDriverInterfaceUUID);
    CFRelease(type);
    if (!supported) return E_NOINTERFACE;
    retain(self);
    *result = self;
    return S_OK;
}

typedef AudioServerPlugInDriverRef Driver;
typedef const AudioObjectPropertyAddress *Address;
typedef const AudioServerPlugInIOCycleInfo *Cycle;

static OSStatus initialize(Driver self, AudioServerPlugInHostRef server) {
    host = server;
    mach_timebase_info_data_t timebase;
    mach_timebase_info(&timebase);
    ticksPerFrame = 1e9 * timebase.denom / timebase.numer / Rate;
    anchor = mach_absolute_time();
    return noErr;
}

static bool isDevice(AudioObjectID id) { return id == Mic || id == Feed; }

static OSStatus create(Driver self, CFDictionaryRef properties, const AudioServerPlugInClientInfo *client,
                       AudioObjectID *device) {
    return kAudioHardwareUnsupportedOperationError;
}
static OSStatus destroy(Driver self, AudioObjectID device) {
    return kAudioHardwareUnsupportedOperationError;
}
static OSStatus configure(Driver self, AudioObjectID device, UInt64 action, void *info) {
    return kAudioHardwareUnsupportedOperationError;
}
static OSStatus clientChanged(Driver self, AudioObjectID device, const AudioServerPlugInClientInfo *client) {
    return isDevice(device) ? noErr : kAudioHardwareBadDeviceError;
}

static CFStringRef uid(AudioObjectID id) {
    return id == Mic ? CFSTR("app.speechrelay.driver.input") : CFSTR("app.speechrelay.driver.feed");
}
static const AudioStreamBasicDescription format = {
    .mSampleRate = Rate, .mFormatID = kAudioFormatLinearPCM, .mFormatFlags = kAudioFormatFlagsNativeFloatPacked,
    .mBytesPerPacket = sizeof(Float32), .mFramesPerPacket = 1, .mBytesPerFrame = sizeof(Float32),
    .mChannelsPerFrame = 1, .mBitsPerChannel = 32
};

// HasProperty, size queries and reads all use the same table. Only lists permit partial reads.
static OSStatus property(AudioObjectID id, Address address, UInt32 qualifierSize, const void *qualifier,
                         UInt32 capacity, UInt32 *size, void *out) {
    if (id < Plugin || id > FeedStream) return kAudioHardwareBadObjectError;
    if (!address || address->mElement != kAudioObjectPropertyElementMain) return kAudioHardwareUnknownPropertyError;
    const bool device = isDevice(id);
    const bool input = id == Mic || id == MicStream;
    const bool matches = address->mScope == kAudioObjectPropertyScopeGlobal ||
        address->mScope == (input ? kAudioObjectPropertyScopeInput : kAudioObjectPropertyScopeOutput);
    const AudioObjectID children[] = { id == Plugin ? Mic : id + 1, Feed };
    const UInt32 count = id == Plugin ? 2 : (device && matches ? 1 : 0);
    const UInt32 selector = address->mSelector;

#define VALUE(type, expr) do { \
    *size = sizeof(type); \
    if (out) { \
        if (capacity < *size) return kAudioHardwareBadPropertySizeError; \
        type value = (expr); \
        memcpy(out, &value, *size); \
    } \
    return noErr; \
} while (0)
#define NUMBER(expr) VALUE(UInt32, (expr))
#define STRING(expr) VALUE(CFStringRef, (CFStringRef)CFRetain(expr))

    switch (selector) {
        case kAudioObjectPropertyBaseClass: NUMBER(kAudioObjectClassID);
        case kAudioObjectPropertyClass:
            NUMBER(id == Plugin ? kAudioPlugInClassID : device ? kAudioDeviceClassID : kAudioStreamClassID);
        case kAudioObjectPropertyOwner: NUMBER(id == Plugin ? kAudioObjectUnknown : device ? Plugin : id - 1);
        case kAudioObjectPropertyManufacturer: STRING(CFSTR("Speech Relay"));
        case kAudioObjectPropertyName:
            STRING(id == Plugin ? CFSTR("Speech Relay") : input ? CFSTR("Speech Relay Mic") : CFSTR("Speech Relay Feed"));
        case kAudioObjectPropertyOwnedObjects:
        case kAudioPlugInPropertyDeviceList:
        case kAudioDevicePropertyStreams:
            if ((selector == kAudioPlugInPropertyDeviceList && id != Plugin) ||
                (selector == kAudioDevicePropertyStreams && !device)) return kAudioHardwareUnknownPropertyError;
            *size = (out && capacity / sizeof(AudioObjectID) < count ? capacity / sizeof(AudioObjectID) : count)
                    * sizeof(AudioObjectID);
            if (out) memcpy(out, children, *size);
            return noErr;
    }

    if (id == Plugin) {
        switch (selector) {
            case kAudioPlugInPropertyBundleID: STRING(CFSTR("app.speechrelay.driver"));
            case kAudioPlugInPropertyResourceBundle: STRING(CFSTR(""));
            case kAudioPlugInPropertyTranslateUIDToDevice: {
                CFStringRef key = NULL;
                if (out) {
                    if (!qualifier || qualifierSize != sizeof(key)) return kAudioHardwareBadPropertySizeError;
                    memcpy(&key, qualifier, sizeof(key));
                    if (!key || CFGetTypeID(key) != CFStringGetTypeID()) return kAudioHardwareIllegalOperationError;
                }
                NUMBER(CFEqual(key, uid(Mic)) ? Mic : CFEqual(key, uid(Feed)) ? Feed : kAudioObjectUnknown);
            }
        }
    } else if (device) {
        switch (selector) {
            case kAudioDevicePropertyDeviceUID:
            case kAudioDevicePropertyModelUID: STRING(uid(id));
            case kAudioDevicePropertyTransportType: NUMBER(kAudioDeviceTransportTypeVirtual);
            case kAudioDevicePropertyRelatedDevices: NUMBER(id);
            case kAudioDevicePropertyClockDomain: NUMBER(0);
            case kAudioDevicePropertyDeviceIsAlive: NUMBER(1);
            case kAudioDevicePropertyDeviceIsRunning: NUMBER(running[id] != 0);
            case kAudioDevicePropertyDeviceCanBeDefaultDevice: NUMBER(input && matches);
            case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice: NUMBER(0);
            case kAudioDevicePropertyIsHidden: NUMBER(!input);
            case kAudioDevicePropertyLatency: NUMBER(input ? Period : 0);
            case kAudioDevicePropertySafetyOffset: NUMBER(0);
            case kAudioDevicePropertyNominalSampleRate: VALUE(Float64, Rate);
            case kAudioDevicePropertyAvailableNominalSampleRates:
                VALUE(AudioValueRange, ((AudioValueRange){ Rate, Rate }));
            case kAudioDevicePropertyZeroTimeStampPeriod: NUMBER(Period);
            case kAudioObjectPropertyControlList: *size = 0; return noErr;
        }
    } else {
        switch (selector) {
            case kAudioStreamPropertyIsActive: NUMBER(enabled[id]);
            case kAudioStreamPropertyDirection: NUMBER(input);
            case kAudioStreamPropertyTerminalType: NUMBER(input ? kAudioStreamTerminalTypeMicrophone : kAudioStreamTerminalTypeSpeaker);
            case kAudioStreamPropertyStartingChannel: NUMBER(1);
            case kAudioStreamPropertyLatency: NUMBER(0);
            case kAudioStreamPropertyVirtualFormat:
            case kAudioStreamPropertyPhysicalFormat: VALUE(AudioStreamBasicDescription, format);
            case kAudioStreamPropertyAvailableVirtualFormats:
            case kAudioStreamPropertyAvailablePhysicalFormats:
                VALUE(AudioStreamRangedDescription, ((AudioStreamRangedDescription){ format, { Rate, Rate } }));
        }
    }
    return kAudioHardwareUnknownPropertyError;
#undef STRING
#undef NUMBER
#undef VALUE
}

static Boolean has(Driver self, AudioObjectID id, pid_t pid, Address address) {
    UInt32 size;
    return property(id, address, 0, NULL, 0, &size, NULL) == noErr;
}
static OSStatus settable(Driver self, AudioObjectID id, pid_t pid, Address address, Boolean *result) {
    if (!has(self, id, pid, address)) return kAudioHardwareUnknownPropertyError;
    *result = address->mSelector == kAudioStreamPropertyIsActive;
    return noErr;
}
static OSStatus dataSize(Driver self, AudioObjectID id, pid_t pid, Address address, UInt32 length,
                         const void *qualifier, UInt32 *size) {
    return property(id, address, length, qualifier, 0, size, NULL);
}
static OSStatus get(Driver self, AudioObjectID id, pid_t pid, Address address, UInt32 length,
                    const void *qualifier, UInt32 capacity, UInt32 *size, void *out) {
    return property(id, address, length, qualifier, capacity, size, out);
}
static OSStatus set(Driver self, AudioObjectID id, pid_t pid, Address address, UInt32 length,
                    const void *qualifier, UInt32 size, const void *data) {
    Boolean writable;
    OSStatus status = settable(self, id, pid, address, &writable);
    if (status) return status;
    if (!writable) return kAudioHardwareIllegalOperationError;
    if (!data || size != sizeof(UInt32)) return kAudioHardwareBadPropertySizeError;
    UInt32 flag;
    memcpy(&flag, data, sizeof(flag));
    bool active = flag != 0;
    if (atomic_exchange(&enabled[id], active) != active) host->PropertiesChanged(host, id, 1, address);
    return noErr;
}

// Both devices share the same epoch even when they start at different times.
// Each slot publishes its timestamp and mono sample together, without an IO lock.
_Static_assert(ATOMIC_LLONG_LOCK_FREE == 2, "Requires lock-free 64-bit atomics");
static _Atomic(UInt64) frames[RingFrames];

static OSStatus start(Driver self, AudioObjectID device, UInt32 client) {
    if (!isDevice(device)) return kAudioHardwareBadDeviceError;
    if (!running[device]) {
        for (UInt32 i = 0; i < RingFrames; ++i) atomic_store_explicit(&frames[i], 0, memory_order_relaxed);
    }
    ++running[device];
    return noErr;
}

static OSStatus stop(Driver self, AudioObjectID device, UInt32 client) {
    if (!isDevice(device)) return kAudioHardwareBadDeviceError;
    unsigned count = running[device];
    do {
        if (!count) return kAudioHardwareIllegalOperationError;
    } while (!atomic_compare_exchange_weak(&running[device], &count, count - 1));
    return noErr;
}

static OSStatus clockStamp(Driver self, AudioObjectID device, UInt32 client, Float64 *sample, UInt64 *ticks, UInt64 *seed) {
    if (!isDevice(device)) return kAudioHardwareBadDeviceError;
    *sample = floor((mach_absolute_time() - anchor) / (ticksPerFrame * Period)) * Period;
    *ticks = anchor + (UInt64)(*sample * ticksPerFrame);
    *seed = 1;
    return noErr;
}

static OSStatus willDo(Driver self, AudioObjectID device, UInt32 client, UInt32 operation, Boolean *will, Boolean *inPlace) {
    if (!isDevice(device)) return kAudioHardwareBadDeviceError;
    *will = operation == (device == Mic ? kAudioServerPlugInIOOperationReadInput : kAudioServerPlugInIOOperationWriteMix);
    *inPlace = true;
    return noErr;
}

static OSStatus boundary(Driver self, AudioObjectID device, UInt32 client, UInt32 operation, UInt32 count, Cycle cycle) {
    return noErr;
}

static OSStatus transfer(Driver self, AudioObjectID device, AudioObjectID stream, UInt32 client, UInt32 operation,
                         UInt32 count, Cycle cycle, void *buffer, void *secondary) {
    Boolean supported, inPlace;
    if (willDo(self, device, client, operation, &supported, &inPlace) || !supported || stream != device + 1)
        return kAudioHardwareIllegalOperationError;
    if (!cycle || !buffer || count > RingFrames) return kAudioHardwareBadPropertySizeError;
    const bool read = device == Mic;
    if (!running[Mic] || !running[Feed] || !enabled[MicStream] || !enabled[FeedStream]) {
        if (read) memset(buffer, 0, count * sizeof(Float32));
        return noErr;
    }
    // Read one period behind the feed. Missing, late and overwritten samples are silent.
    const Float64 sample = read ? cycle->mInputTime.mSampleTime - Period : cycle->mOutputTime.mSampleTime;
    if (!isfinite(sample) || sample < -RingFrames || sample >= 0x1p63) return kAudioHardwareIllegalOperationError;
    UInt32 frame = (UInt32)(SInt64)llround(sample);
    Float32 *audio = buffer;
    for (UInt32 i = 0; i < count; ++i, ++frame) {
        _Atomic(UInt64) *slot = &frames[frame % RingFrames];
        UInt32 bits;
        if (read) {
            UInt64 packed = atomic_load_explicit(slot, memory_order_relaxed);
            bits = (UInt32)(packed >> 32) == frame ? (UInt32)packed : 0;
            memcpy(&audio[i], &bits, sizeof(bits));
        } else {
            memcpy(&bits, &audio[i], sizeof(bits));
            atomic_store_explicit(slot, ((UInt64)frame << 32) | bits, memory_order_relaxed);
        }
    }
    return noErr;
}

static AudioServerPlugInDriverInterface callbacks = {
    .QueryInterface = query, .AddRef = retain, .Release = release, .Initialize = initialize,
    .CreateDevice = create, .DestroyDevice = destroy, .AddDeviceClient = clientChanged,
    .RemoveDeviceClient = clientChanged, .PerformDeviceConfigurationChange = configure,
    .AbortDeviceConfigurationChange = configure, .HasProperty = has, .IsPropertySettable = settable,
    .GetPropertyDataSize = dataSize, .GetPropertyData = get, .SetPropertyData = set,
    .StartIO = start, .StopIO = stop, .GetZeroTimeStamp = clockStamp, .WillDoIOOperation = willDo,
    .BeginIOOperation = boundary, .DoIOOperation = transfer, .EndIOOperation = boundary
};

// Load the release binary through its declared factory, without installing a system driver.
#include <CoreAudio/AudioServerPlugIn.h>
#include <CoreFoundation/CFPlugInCOM.h>
#include <assert.h>
#include <stdio.h>
#include <string.h>

static AudioServerPlugInDriverRef driver;
static AudioObjectID mic, feed, reader, writer;
enum { frames = 480 };
static UInt32 period;

static UInt32 number(AudioObjectID id, AudioObjectPropertySelector selector, AudioObjectPropertyScope scope) {
    AudioObjectPropertyAddress key = {selector, scope, 0};
    UInt32 value, size;
    assert((*driver)->HasProperty(driver, id, 0, &key));
    assert((*driver)->GetPropertyDataSize(driver, id, 0, &key, 0, NULL, &size) == noErr);
    assert(size == sizeof(value));
    assert((*driver)->GetPropertyData(driver, id, 0, &key, 0, NULL, size, &size, &value) == noErr);
    return value;
}

static AudioObjectID lookup(CFStringRef uid) {
    AudioObjectPropertyAddress key = {kAudioPlugInPropertyTranslateUIDToDevice, kAudioObjectPropertyScopeGlobal, 0};
    AudioObjectID id;
    UInt32 size;
    assert((*driver)->GetPropertyData(driver, kAudioObjectPlugInObject, 0, &key, sizeof(uid), &uid,
                                     sizeof(id), &size, &id) == noErr && size == sizeof(id));
    return id;
}

static void checkDevice(AudioObjectID device, AudioObjectID stream, bool input) {
    UInt32 scope = input ? kAudioObjectPropertyScopeInput : kAudioObjectPropertyScopeOutput;
    assert(number(device, kAudioDevicePropertyTransportType, kAudioObjectPropertyScopeGlobal) == kAudioDeviceTransportTypeVirtual);
    assert(number(device, kAudioDevicePropertyDeviceCanBeDefaultDevice, scope) == input);
    assert(number(device, kAudioDevicePropertyDeviceCanBeDefaultSystemDevice, scope) == 0);
    assert(number(device, kAudioDevicePropertyIsHidden, kAudioObjectPropertyScopeGlobal) == !input);
    assert(number(stream, kAudioStreamPropertyDirection, kAudioObjectPropertyScopeGlobal) == input);
    AudioObjectPropertyAddress key = {kAudioDevicePropertyStreams, input ? kAudioObjectPropertyScopeOutput : kAudioObjectPropertyScopeInput, 0};
    UInt32 size;
    assert((*driver)->GetPropertyDataSize(driver, device, 0, &key, 0, NULL, &size) == noErr && !size);
    key = (AudioObjectPropertyAddress){kAudioStreamPropertyVirtualFormat, kAudioObjectPropertyScopeGlobal, 0};
    AudioStreamBasicDescription format;
    assert((*driver)->GetPropertyData(driver, stream, 0, &key, 0, NULL, 1, &size, &format) == kAudioHardwareBadPropertySizeError);
    assert((*driver)->GetPropertyData(driver, stream, 0, &key, 0, NULL, sizeof(format), &size, &format) == noErr);
    assert(size == sizeof(format) && format.mSampleRate == 48000 && format.mChannelsPerFrame == 1);
    assert(format.mBytesPerFrame == 4 && format.mFormatFlags == kAudioFormatFlagsNativeFloatPacked);
}

static void transferBlock(bool read, UInt64 frame, UInt32 count, float *buffer) {
    AudioServerPlugInIOCycleInfo cycle = {0};
    cycle.mInputTime.mSampleTime = frame + period;
    cycle.mOutputTime.mSampleTime = frame;
    UInt32 op = read ? kAudioServerPlugInIOOperationReadInput : kAudioServerPlugInIOOperationWriteMix;
    assert((*driver)->DoIOOperation(driver, read ? mic : feed, read ? reader : writer, 0,
                                  op, count, &cycle, buffer, NULL) == noErr);
}

static void transfer(bool read, UInt64 frame, float *buffer) {
    transferBlock(read, frame, frames, buffer);
}

static void silent(UInt64 frame) {
    float received[frames];
    memset(received, 0xff, sizeof(received));
    transfer(true, frame, received);
    for (UInt32 i = 0; i < frames; i++) assert(received[i] == 0);
}

static void checkMultipleClients(void) {
    // Two clients share the same input, with 256-frame writes and 480-frame reads.
    float source[3840], readback[3840];
    for (UInt32 i = 0; i < 3840; ++i) source[i] = (float)i / 4096;
    assert((*driver)->StartIO(driver, mic, 3) == noErr);
    for (UInt32 i = 0; i < 3840; i += 256) transferBlock(false, i, 256, source + i);
    for (int client = 0; client < 2; ++client) {
        for (UInt32 i = 0; i < 3840; i += frames) transfer(true, i, readback + i);
        assert(!memcmp(source, readback, sizeof(source)));
        if (client == 0) assert((*driver)->StopIO(driver, mic, 3) == noErr);
    }
    assert(number(mic, kAudioDevicePropertyDeviceIsRunning, kAudioObjectPropertyScopeGlobal) == 1);
    silent(3840);
    Float64 sample[2];
    UInt64 ticks[2], seed[2];
    for (int i = 0; i < 2; ++i) {
        assert((*driver)->GetZeroTimeStamp(driver, i ? feed : mic, 0, &sample[i], &ticks[i], &seed[i]) == noErr);
        assert((UInt64)sample[i] % period == 0 && ticks[i] > 0);
    }
    assert(sample[1] >= sample[0] && ticks[1] >= ticks[0] && seed[0] == seed[1]);
}

int main(int argc, char **argv) {
    assert(argc == 2);
    CFURLRef url = CFURLCreateFromFileSystemRepresentation(NULL, (const UInt8 *)argv[1], strlen(argv[1]), true);
    CFPlugInRef plugin = CFPlugInCreate(NULL, url);
    assert(plugin);
    CFArrayRef factories = CFPlugInFindFactoriesForPlugInTypeInPlugIn(kAudioServerPlugInTypeUUID, plugin);
    assert(factories && CFArrayGetCount(factories) == 1);
    IUnknownVTbl **instance = CFPlugInInstanceCreate(NULL, CFArrayGetValueAtIndex(factories, 0), kAudioServerPlugInTypeUUID);
    assert(instance);
    assert((*instance)->QueryInterface(instance, CFUUIDGetUUIDBytes(kAudioServerPlugInDriverInterfaceUUID),
                                       (LPVOID *)&driver) == S_OK);
    AudioServerPlugInHostInterface host = {0};
    assert((*driver)->Initialize(driver, &host) == noErr);

    mic = lookup(CFSTR("app.speechrelay.driver.input"));
    feed = lookup(CFSTR("app.speechrelay.driver.feed"));
    assert(mic && feed && mic != feed && !lookup(CFSTR("unrelated")));
    reader = number(mic, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput);
    writer = number(feed, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput);
    checkDevice(mic, reader, true);
    checkDevice(feed, writer, false);
    period = number(mic, kAudioDevicePropertyLatency, kAudioObjectPropertyScopeInput);
    assert(period && period <= 1024);
    assert((*driver)->StartIO(driver, mic, 1) == noErr);
    silent(0);
    assert((*driver)->StartIO(driver, feed, 2) == noErr);
    silent(480);
    checkMultipleClients();
    float sent[frames], received[frames];
    UInt64 frame = UINT32_MAX - 50000;
    for (int i = 0; i < 400; ++i, frame += frames) {
        for (UInt32 j = 0; j < frames; j++) sent[j] = (float)(i + j) / 1000;
        transfer(false, frame, sent);
        transfer(true, frame, received);
        assert(!memcmp(sent, received, sizeof(sent)));
    }
    silent(frame);
    transfer(false, frame, sent);
    assert((*driver)->StopIO(driver, mic, 1) == noErr);
    assert((*driver)->StartIO(driver, mic, 1) == noErr);
    silent(frame);
    transfer(false, frame, sent);
    assert((*driver)->StopIO(driver, feed, 2) == noErr);
    silent(frame);
    assert((*driver)->StopIO(driver, mic, 1) == noErr);
    assert((*driver)->StopIO(driver, mic, 1) == kAudioHardwareIllegalOperationError);
    assert((*driver)->Release(driver) == 1);
    assert((*instance)->Release(instance) == 0);
    CFRelease(factories);
    CFRelease(plugin);
    CFRelease(url);
    puts("Verified HAL factory, formats, eligibility, feed, multiple clients, 256/480-frame IO, wrap and reconnect silence.");
}

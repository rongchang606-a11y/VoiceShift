#import "AudioGuard.h"
#include <math.h>

static void check(NSString *failure) {
    if (failure) {
        NSLog(@"%@", failure);
        exit(1);
    }
}

static void render(double rate) {
    AVAudioEngine *graph = [AVAudioEngine new];
    AVAudioPlayerNode *mic = [AVAudioPlayerNode new];
    AVAudioMixerNode *adapter = [AVAudioMixerNode new];
    AVAudioUnitTimePitch *pitch = [AVAudioUnitTimePitch new];
    pitch.pitch = 500;
    AVAudioFormat *source = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:rate channels:1];
    AVAudioFormat *fx = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:48000 channels:2];
    [graph attachNode:mic];
    [graph attachNode:adapter];
    [graph attachNode:pitch];
    check(VSConnect(graph, mic, adapter, source));
    check(VSConnect(graph, adapter, pitch, fx));
    check(VSConnect(graph, pitch, graph.mainMixerNode, fx));
    NSError *error = nil;
    if (![graph enableManualRenderingMode:AVAudioEngineManualRenderingModeOffline
                                  format:fx maximumFrameCount:1024 error:&error]) {
        check(error.localizedDescription ?: @"offline setup failed");
    }
    AVAudioPCMBuffer *tone = [[AVAudioPCMBuffer alloc] initWithPCMFormat:source frameCapacity:rate];
    tone.frameLength = rate;
    for (int i = 0; i < rate; ++i) tone.floatChannelData[0][i] = 0.1*sin(2*M_PI*440*i/rate);
    [mic scheduleBuffer:tone completionHandler:nil];
    check(VSStart(graph, mic));
    AVAudioPCMBuffer *out = [[AVAudioPCMBuffer alloc] initWithPCMFormat:fx frameCapacity:1024];
    int crossings = 0;
    float last = 0;
    for (int i = 0; i < 40; ++i) {
        if ([graph renderOffline:1024 toBuffer:out error:&error] != AVAudioEngineManualRenderingStatusSuccess)
            check(error.localizedDescription ?: @"render failed");
        for (int j = 0; j < out.frameLength; ++j) {
            float x = out.floatChannelData[0][j];
            if (!isfinite(x)) check(@"invalid signal");
            if (i >= 10 && last <= 0 && x > 0) crossings++;
            last = x;
        }
    }
    VSDiscard(graph, NO);
    double hz = crossings * 48000.0 / (30*1024);
    NSLog(@"%.0f Hz input rate, pitched tone %.1f Hz", rate, hz);
    if (fabs(hz - 587.33) > 25) check(@"unexpected pitch");
}

int main(void) {
    @autoreleasepool {
        render(44100);
        render(48000);
    }
    return 0;
}

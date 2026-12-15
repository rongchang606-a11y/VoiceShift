#import "AudioGuard.h"

// AVFAudio may raise NSException for a route/format mismatch. Keep the
// exception inside Objective-C and retire the graph on the first failure.
NSString *VSConnect(AVAudioEngine *engine, AVAudioNode *source,
                    AVAudioNode *target, AVAudioFormat *format) {
    @try {
        [engine connect:source to:target format:format];
        return nil;
    } @catch (NSException *exception) {
        return exception.reason ?: exception.name;
    }
}

NSString *VSInstallTap(AVAudioInputNode *input, AVAudioNodeTapBlock block) {
    @try {
        [input installTapOnBus:0 bufferSize:2048 format:nil block:block];
        return nil;
    } @catch (NSException *exception) {
        return exception.reason ?: exception.name;
    }
}

NSString *VSStart(AVAudioEngine *engine, AVAudioPlayerNode *player) {
    @try {
        [engine prepare];
        NSError *error = nil;
        if (![engine startAndReturnError:&error]) {
            return error.localizedDescription ?: @"音频引擎无法启动";
        }
        [player play];
        return nil;
    } @catch (NSException *exception) {
        return exception.reason ?: exception.name;
    }
}

void VSDiscard(AVAudioEngine *engine, BOOL tapped) {
    @try {
        if (engine.isRunning) [engine stop];
        if (tapped) [engine.inputNode removeTapOnBus:0];
    } @catch (NSException *exception) {
        NSLog(@"Audio teardown failed: %@", exception.name);
    }
}

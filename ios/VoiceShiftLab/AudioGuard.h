#pragma once
#import <AVFoundation/AVFoundation.h>

NS_ASSUME_NONNULL_BEGIN
NSString * _Nullable VSConnect(AVAudioEngine *engine, AVAudioNode *source,
                               AVAudioNode *target, AVAudioFormat *format);
NSString * _Nullable VSInstallTap(AVAudioInputNode *input, AVAudioNodeTapBlock block);
NSString * _Nullable VSStart(AVAudioEngine *engine, AVAudioPlayerNode * _Nullable player);
void VSDiscard(AVAudioEngine *engine, BOOL tapped);
NS_ASSUME_NONNULL_END

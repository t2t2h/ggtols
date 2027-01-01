#pragma once
#include <AudioToolbox/AudioToolbox.h>

// اعتراض ضبط وحدة الصوت لالتقاط صوت الغرفة (يُربط من SHRebind.c)
OSStatus sh_AudioUnitSetProperty(AudioUnit, AudioUnitPropertyID, AudioUnitScope,
                                 AudioUnitElement, const void *, UInt32);

#ifdef __OBJC__
#import <Foundation/Foundation.h>
@interface SHNumbers : NSObject
+ (instancetype)shared;
- (void)setEnabled:(BOOL)on;
- (BOOL)enabled;
- (NSString *)status;
// الإرسال التلقائي: 0 = إيقاف ، 1..3 = أرسل كل رقم بهذا العدد من الخانات
@property (nonatomic) NSInteger sendDigits;
@end
#endif

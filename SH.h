#pragma once
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <AudioToolbox/AudioToolbox.h>

// ===== SHSettingsManager =====
@interface SHSettingsManager : NSObject
+ (instancetype)shared;
- (void)load;
- (void)save;
- (BOOL)audioEnabled;
- (void)setAudioEnabled:(BOOL)v;
- (BOOL)ms0;
- (void)setMs0:(BOOL)v;
- (BOOL)ultraLowLatencyLevel;
- (void)setUltraLowLatencyLevel:(BOOL)v;
- (BOOL)restrictSession;
- (void)setRestrictSession:(BOOL)v;
- (NSInteger)areaCode;
- (void)setAreaCode:(NSInteger)v;
- (float)volume;
- (void)setVolume:(float)v;
- (int)ringSize;
- (void)setRingSize:(int)v;
- (BOOL)vpnEnabled;
- (void)setVpnEnabled:(BOOL)v;
- (NSInteger)relayIndex;
- (void)setRelayIndex:(NSInteger)v;
@end

// ===== SHRoomBoost (صوت غرف التطبيق) =====
@interface SHRoomBoost : NSObject
+ (void)install;
+ (void)setEnabled:(BOOL)on;
+ (void)setMs0:(BOOL)on;
+ (void)setUltraLowLatencyLevel:(BOOL)on;
+ (void)setRestrictSession:(BOOL)on;
+ (void)setAreaCode:(NSInteger)code;
+ (void)setVolume:(float)v;
+ (BOOL)engineFound;
+ (int)deviceLatencyMs;
+ (NSString *)detectedEngine;
+ (BOOL)zegoScenarioApplied;
+ (BOOL)zegoBufferApplied;
@end

// ===== SHRelayEngine (تسريع الشبكة داخل الغرفة - مبني على مشروع LightSpeed) =====
// يحول حزم الصوت عبر الريلاي (lib.rs). isActive لا ترجع YES إلا إذا رد السيرفر.
@interface SHRelayEngine : NSObject
+ (instancetype)shared;
- (void)install;
- (void)setEnabled:(BOOL)on;
- (BOOL)isActive;
- (NSString *)currentRelayName;
- (int)currentLatencyMs;
@end

// ===== SHMenuManager =====
@interface SHMenuManager : NSObject
+ (instancetype)shared;
- (void)showFloatingButton;
@end

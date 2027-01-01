#import "SHNumbers.h"
#import "SHParse.h"
#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import <Speech/Speech.h>
#include <stdatomic.h>
#include <math.h>
#include <time.h>

// ===== التقاط الصوت المشغَّل (ما يسمعه المستخدم) =====
#define RING (1 << 17)
static int16_t gRing[RING];
static atomic_uint gWrite;
static atomic_bool gCapture;
static double gRate = 48000;

typedef struct {
    AudioUnit unit;
    AURenderCallback proc;
    void *ref;
    AudioStreamBasicDescription fmt;
} SHTap;
static SHTap gTaps[16];
static int gTapCount;
static SHTap *gOwner;       // وحدة واحدة تغذي المخزن حتى لا يختلط الصوت
static uint64_t gOwnerTime;

static OSStatus sh_render(void *ref, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *ts,
                          UInt32 bus, UInt32 frames, AudioBufferList *io) {
    SHTap *tap = ref;
    OSStatus st = tap->proc(tap->ref, flags, ts, bus, frames, io);
    if (st != noErr || !io || !atomic_load(&gCapture)) return st;
    if (flags && (*flags & kAudioUnitRenderAction_OutputIsSilence)) return st;

    const AudioStreamBasicDescription *f = &tap->fmt;
    BOOL isFloat = (f->mFormatFlags & kAudioFormatFlagIsFloat) && f->mBitsPerChannel == 32;
    BOOL isInt16 = !(f->mFormatFlags & kAudioFormatFlagIsFloat) && f->mBitsPerChannel == 16;
    const AudioBuffer *b = &io->mBuffers[0];
    if (f->mFormatID != kAudioFormatLinearPCM || (!isFloat && !isInt16) || !b->mData) return st;

    uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    if (gOwner != tap && now - gOwnerTime < NSEC_PER_SEC) return st;
    gOwner = tap;
    gOwnerTime = now;
    gRate = f->mSampleRate;

    UInt32 step = b->mNumberChannels ? b->mNumberChannels : 1;
    UInt32 avail = b->mDataByteSize / (f->mBitsPerChannel / 8) / step;
    if (frames > avail) frames = avail;
    unsigned w = atomic_load(&gWrite);
    for (UInt32 i = 0; i < frames; i++) {
        int16_t v;
        if (isFloat) {
            float x = ((const float *)b->mData)[i * step];
            v = (int16_t)(fmaxf(-1, fminf(1, x)) * 32767);
        } else {
            v = ((const int16_t *)b->mData)[i * step];
        }
        gRing[w++ & (RING - 1)] = v;
    }
    atomic_store(&gWrite, w);
    return st;
}

static SHTap *findTap(AudioUnit u) {
    for (int i = 0; i < gTapCount; i++) if (gTaps[i].unit == u) return &gTaps[i];
    return NULL;
}

static void readFormat(SHTap *tap) {
    UInt32 size = sizeof tap->fmt;
    AudioUnitGetProperty(tap->unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input,
                         0, &tap->fmt, &size);
}

static BOOL isOutputUnit(AudioUnit u) {
    AudioComponentDescription d = {0};
    AudioComponent c = AudioComponentInstanceGetComponent(u);
    if (!c || AudioComponentGetDescription(c, &d) != noErr) return NO;
    return d.componentType == kAudioUnitType_Output;
}

OSStatus sh_AudioUnitSetProperty(AudioUnit u, AudioUnitPropertyID prop, AudioUnitScope scope,
                                 AudioUnitElement el, const void *data, UInt32 size) {
    if (prop == kAudioUnitProperty_SetRenderCallback && el == 0 && data &&
        size >= sizeof(AURenderCallbackStruct) && isOutputUnit(u)) {
        const AURenderCallbackStruct *cb = data;
        SHTap *tap = findTap(u);
        if (!tap && gTapCount < 16) tap = &gTaps[gTapCount++];
        if (tap && cb->inputProc) {
            tap->unit = u;
            tap->proc = cb->inputProc;
            tap->ref = cb->inputProcRefCon;
            readFormat(tap);
            AURenderCallbackStruct mine = { sh_render, tap };
            return AudioUnitSetProperty(u, prop, scope, el, &mine, sizeof mine);
        }
    }
    OSStatus st = AudioUnitSetProperty(u, prop, scope, el, data, size);
    if (prop == kAudioUnitProperty_StreamFormat) {
        SHTap *tap = findTap(u);
        if (tap) readFormat(tap);
    }
    return st;
}

// ===== الكتابة في الحقل المفتوح عليه الكيبورد =====
static __weak id gResponder;
@interface UIResponder (SHFirst)
- (void)sh_findFirst:(id)sender;
@end
@implementation UIResponder (SHFirst)
- (void)sh_findFirst:(id)sender { gResponder = self; }
@end

static id<UIKeyInput> focusedField(void) {
    gResponder = nil;
    [[UIApplication sharedApplication] sendAction:@selector(sh_findFirst:) to:nil from:nil forEvent:nil];
    id r = gResponder;
    // لا نكتب في خانة القائمة نفسها
    if ([r isKindOfClass:[UIView class]] &&
        [[(UIView *)r window] isKindOfClass:NSClassFromString(@"SHPassWindow")]) return nil;
    return [r conformsToProtocol:@protocol(UIKeyInput)] ? r : nil;
}

// يحاكي ضغط زر الإدخال (Return) في كيبورد الآيفون
static void pressReturn(id<UIKeyInput> field) {
    id f = field;
    if ([f isKindOfClass:[UITextField class]]) {
        UITextField *tf = f;
        if ([tf.delegate respondsToSelector:@selector(textFieldShouldReturn:)])
            [tf.delegate textFieldShouldReturn:tf];
        [tf sendActionsForControlEvents:UIControlEventEditingDidEndOnExit];
    } else if ([f isKindOfClass:[UITextView class]]) {
        UITextView *tv = f;
        BOOL insert = ![tv.delegate respondsToSelector:@selector(textView:shouldChangeTextInRange:replacementText:)] ||
            [tv.delegate textView:tv shouldChangeTextInRange:tv.selectedRange replacementText:@"\n"];
        if (insert) [tv insertText:@"\n"];
    } else {
        [field insertText:@"\n"];
    }
}

// ===== التعرف على الكلام =====
@implementation SHNumbers {
    SFSpeechRecognizer *_recognizer;
    SFSpeechAudioBufferRecognitionRequest *_request;
    SFSpeechRecognitionTask *_task;
    NSTimer *_timer;
    NSString *_text, *_status, *_typed;
    __weak id _field;
    NSMutableString *_buffer;  // أرقام لم تكتمل خاناتها بعد
    CFTimeInterval _bufferTime;
    int _done;                 // أرقام هذه الجملة التي انتهى أمرها
    CFTimeInterval _lastChange;
    CFTimeInterval _changed, _started;
    unsigned _read, _generation;
    BOOL _enabled;
}

+ (instancetype)shared {
    static SHNumbers *inst;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ inst = [self new]; });
    return inst;
}

static NSInteger stored(NSString *key, NSInteger fallback) {
    id v = [[NSUserDefaults standardUserDefaults] objectForKey:key];
    return v ? [v integerValue] : fallback;
}
static void store(NSString *key, NSInteger v) {
    [[NSUserDefaults standardUserDefaults] setInteger:v forKey:key];
}
- (NSInteger)sendDigits { return stored(@"SHSendDigits", 0); }
- (void)setSendDigits:(NSInteger)v {
    store(@"SHSendDigits", MAX(0, MIN(100, v)));
    [_buffer setString:@""];
}

- (BOOL)enabled { return _enabled; }
- (NSString *)status { return _status ?: @"موقوف"; }

- (void)setEnabled:(BOOL)on {
    _enabled = on;
    if (!_buffer) _buffer = [NSMutableString string];
    [_buffer setString:@""];
    _typed = nil;
    atomic_store(&gCapture, on);
    [_timer invalidate];
    _timer = nil;
    [self stopTask];
    if (!on) { _status = @"موقوف"; return; }

    // بدون هذا المفتاح في Info.plist يغلق iOS التطبيق عند طلب الإذن
    if (![[NSBundle mainBundle] objectForInfoDictionaryKey:@"NSSpeechRecognitionUsageDescription"]) {
        _enabled = NO;
        atomic_store(&gCapture, false);
        _status = @"أضف NSSpeechRecognitionUsageDescription";
        return;
    }
    _status = @"بانتظار الإذن";
    [SFSpeechRecognizer requestAuthorization:^(SFSpeechRecognizerAuthorizationStatus s) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!self->_enabled || self->_timer) return;
            if (s != SFSpeechRecognizerAuthorizationStatusAuthorized) {
                self->_status = @"الإذن مرفوض من الإعدادات";
                return;
            }
            self->_recognizer = [[SFSpeechRecognizer alloc]
                initWithLocale:[NSLocale localeWithLocaleIdentifier:@"ar-SA"]];
            self->_read = atomic_load(&gWrite);
            self->_status = gTapCount ? @"أستمع..." : @"ادخل الغرفة من جديد";
            self->_timer = [NSTimer scheduledTimerWithTimeInterval:0.03 target:self
                                                          selector:@selector(tick)
                                                          userInfo:nil repeats:YES];
        });
    }];
}

- (void)stopTask {
    _generation++;
    [_request endAudio];
    [_task cancel];
    _request = nil;
    _task = nil;
    _text = nil;
    if (!self.sendDigits) _typed = nil;   // مع الإرسال يبقى الجزء غير المكتمل متتبعاً
    _done = 0;
}

- (void)startTask {
    if (!_recognizer.isAvailable) { _status = @"التعرف غير متاح (تأكد من الإنترنت)"; return; }
    _request = [SFSpeechAudioBufferRecognitionRequest new];
    _request.shouldReportPartialResults = YES;
    _request.contextualStrings = @[@"صفر", @"واحد", @"اثنين", @"ثلاثة", @"أربعة", @"خمسة",
                                   @"ستة", @"سبعة", @"ثمانية", @"تسعة", @"عشرة", @"مية"];
    _started = CACurrentMediaTime();
    unsigned gen = ++_generation;
    _task = [_recognizer recognitionTaskWithRequest:_request
                                      resultHandler:^(SFSpeechRecognitionResult *result, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (gen != self->_generation) return;
            NSString *t = result.bestTranscription.formattedString;
            if (t.length && ![t isEqualToString:self->_text]) {
                self->_text = t;
                self->_changed = CACurrentMediaTime();
                self->_lastChange = self->_changed;
                [self typeNow];   // كتابة فورية دون انتظار نهاية الجملة
            }
            if (error || result.isFinal) [self flush];
        });
    }];
}

// يستبدل ما كتبناه سابقاً بالنص الجديد (يمسح الفرق فقط)
- (void)replaceTyped:(NSString *)out in:(id<UIKeyInput>)field {
    if (field != _field) { _field = field; _typed = nil; }
    NSString *old = _typed ?: @"";
    NSUInteger same = 0;
    while (same < old.length && same < out.length &&
           [old characterAtIndex:same] == [out characterAtIndex:same]) same++;
    for (NSUInteger i = same; i < old.length; i++) [field deleteBackward];
    if (out.length > same) [field insertText:[out substringFromIndex:same]];
    _typed = out;
}

// يرسل أول count من الخانات ثم يضغط Return
- (void)send:(NSString *)text to:(id<UIKeyInput>)field {
    [self replaceTyped:text in:field];
    pressReturn(field);
    _typed = nil;
    _status = [@"أرسلت: " stringByAppendingString:text];
    // بعض الشاشات تغلق الكيبورد بعد الإرسال، فنعيد فتحه للرقم التالي
    UIView *view = [(id)field isKindOfClass:[UIView class]] ? (UIView *)field : nil;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (view.window && !view.isFirstResponder) [view becomeFirstResponder];
    });
}

// يكتب الأرقام فوراً. في وضع الإرسال يعيد YES إذا تقدم خطوة
- (BOOL)typeNow {
    static int nums[512];
    int n = _text ? sh_parse_numbers(_text.UTF8String, nums, 512) : 0;
    id<UIKeyInput> field = focusedField();
    if (!field) {
        if (n) _status = [NSString stringWithFormat:@"افتح الكيبورد، سمعت: %d", nums[n - 1]];
        return NO;
    }
    NSUInteger digits = self.sendDigits;

    if (digits == 0) {
        NSMutableString *out = [NSMutableString string];
        for (int i = 0; i < n; i++) [out appendFormat:@"%d ", nums[i]];
        [self replaceTyped:out in:field];
        if (n) _status = [@"كتبت: " stringByAppendingString:out];
        return NO;
    }

    if (_buffer.length >= digits) {
        [self send:[_buffer substringToIndex:digits] to:field];
        [_buffer deleteCharactersInRange:NSMakeRange(0, digits)];
        return YES;
    }
    if (_done >= n) return NO;

    int v = nums[_done];
    NSString *text = [NSString stringWithFormat:@"%d", v];
    // رقم مطابق تماماً للخانات المطلوبة يلغي أي بقايا سابقة
    NSString *joined = text.length == digits ? text : [_buffer stringByAppendingString:text];

    // انتظار قصير فقط إذا كان الرقم قابلاً للزيادة (5 -> 25 ، 100 -> 187)
    CFTimeInterval wait = 0;
    if (v >= 1 && v <= 9) wait = 0.6;
    else if (v >= 100 && v % 100 == 0) wait = 0.5;
    else if (v >= 100 && v % 100 < 10) wait = 0.3;
    if (_done == n - 1 && CACurrentMediaTime() - _lastChange < wait) {
        [self replaceTyped:[joined substringToIndex:MIN(joined.length, digits)] in:field];
        return NO;
    }

    [_buffer setString:joined];
    _bufferTime = CACurrentMediaTime();
    _done++;
    if (_buffer.length < digits) {
        [self replaceTyped:_buffer in:field];
        _status = [@"بانتظار باقي الخانات: " stringByAppendingString:_buffer];
    }
    return YES;
}

// ينهي الجملة الحالية ويبدأ من جديد
- (void)flush {
    // انتهت الجملة: الرقم الأخير اكتمل فلا داعي للانتظار
    if (_text && self.sendDigits) { _lastChange = 0; while ([self typeNow]) {} }
    [self stopTask];
}

- (void)tick {
    unsigned w = atomic_load(&gWrite);
    unsigned count = w - _read;
    if (count > RING / 2) { _read = w - RING / 2; count = RING / 2; }
    if (count) {
        AVAudioFormat *fmt = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:gRate channels:1];
        AVAudioPCMBuffer *buf = [[AVAudioPCMBuffer alloc] initWithPCMFormat:fmt frameCapacity:count];
        buf.frameLength = count;
        float *dst = buf.floatChannelData[0];
        int peak = 0;
        for (unsigned i = 0; i < count; i++) {
            int16_t v = gRing[_read++ & (RING - 1)];
            if (abs(v) > peak) peak = abs(v);
            dst[i] = v / 32768.0f;
        }
        // لا نفتح جلسة تعرف إلا عند وجود صوت
        if (!_request && peak > 600) [self startTask];
        [_request appendAudioPCMBuffer:buf];
    }
    // إعادة الفحص حتى يُرسل الرقم بعد ثباته
    if (_text && self.sendDigits) [self typeNow];
    CFTimeInterval now = CACurrentMediaTime();
    if (self.sendDigits) {
        if (_buffer.length >= (NSUInteger)self.sendDigits) [self typeNow];
        // بقايا ناقصة مر عليها وقت طويل تُمسح
        else if (_buffer.length && !_text && now - _bufferTime > 6) {
            id<UIKeyInput> field = focusedField();
            if (field) [self replaceTyped:@"" in:field];
            [_buffer setString:@""];
        }
    }
    if (_text && now - _changed > 1.0) [self flush];
    else if (_request && now - _started > 45) [self flush];
}
@end

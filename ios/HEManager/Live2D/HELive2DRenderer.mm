#import "HELive2DRenderer.h"
#import <ImageIO/ImageIO.h>
#import <QuartzCore/QuartzCore.h>

#if HE_CUBISM_NATIVE
#include "CubismFramework.hpp"
#include "CubismModelSettingJson.hpp"
#include "Effect/CubismPose.hpp"
#include "Id/CubismIdManager.hpp"
#include "Math/CubismTargetPoint.hpp"
#include "Model/CubismModel.hpp"
#include "Model/CubismUserModel.hpp"
#include "Motion/CubismMotion.hpp"
#include "Physics/CubismPhysics.hpp"
#include "Rendering/Metal/CubismDeviceInfo_Metal.hpp"
#include "Rendering/Metal/CubismOffscreenManager_Metal.hpp"
#include "Rendering/Metal/CubismRenderer_Metal.hpp"
#include <algorithm>
#include <memory>
#include <vector>

namespace {
using namespace Live2D::Cubism::Framework;
using namespace Live2D::Cubism::Framework::Rendering;

class Allocator final : public ICubismAllocator {
    void *Allocate(csmSizeType size) override { return malloc(size); }
    void Deallocate(void *memory) override { free(memory); }
    void *AllocateAligned(csmSizeType size, csmUint32 alignment) override {
        void *memory = nullptr;
        return posix_memalign(&memory, std::max(size_t(alignment), sizeof(void *)), size) == 0 ? memory : nullptr;
    }
    void DeallocateAligned(void *memory) override { free(memory); }
};

const csmByte *Bytes(NSData *data) { return static_cast<const csmByte *>(data.bytes); }

class Model final : public CubismUserModel {
public:
    bool play(NSData *data, bool loop, float fadeIn, float fadeOut) {
        if (!data.length) return false;
        auto *motion = CubismMotion::Create(Bytes(data), static_cast<csmSizeInt>(data.length),
                                           nullptr, nullptr, true);
        if (!motion) return false;
        motion->SetLoop(loop);
        motion->SetLoopFadeIn(false);
        if (fadeIn >= 0) motion->SetFadeInTime(fadeIn);
        if (fadeOut >= 0) motion->SetFadeOutTime(fadeOut);
        _motionManager->SetReservePriority(3);
        _motionManager->StartMotionPriority(motion, true, 3);
        return true;
    }

    bool finished() { return _motionManager->IsFinished(); }

    void startAmbient(NSData *data) {
        if (!data.length) return;
        auto *motion = CubismMotion::Create(Bytes(data), static_cast<csmSizeInt>(data.length),
                                           nullptr, nullptr, true);
        if (!motion) return;
        motion->SetLoop(true);
        motion->SetLoopFadeIn(false);
        motion->SetFadeInTime(0);
        motion->SetFadeOutTime(0);
        ambient = std::make_unique<CubismMotionManager>();
        ambient->StartMotionPriority(motion, true, 1);
    }

    void advance(float delta, void (^beforeMotion)(void), void (^afterMotion)(void)) {
        _model->LoadParameters();
        beforeMotion();
        _motionManager->UpdateMotion(_model, delta);
        _model->SaveParameters();
        if (ambient) ambient->UpdateMotion(_model, delta);
        afterMotion();

        _dragManager->Update(delta);
        float x = _dragManager->GetX();
        float y = _dragManager->GetY();
        addGaze(0, x * 25);
        addGaze(1, y * 25);
        addGaze(2, x * y * -20);
        addGaze(3, x * 8);
        addGaze(4, x);
        addGaze(5, y);
        if (_physics) _physics->Evaluate(_model, delta);
        if (_pose) _pose->UpdateParameters(_model, delta);
        _model->Update();
    }

    void bindGaze() {
        const char *ids[] = {"ParamAngleX", "ParamAngleY", "ParamAngleZ", "ParamBodyAngleX", "ParamEyeBallX", "ParamEyeBallY"};
        for (int i = 0; i < 6; ++i) gazeIndices[i] = parameterIndex(ids[i]);
    }

    int parameterIndex(const char *name) {
        int index = _model->GetParameterIndex(CubismFramework::GetIdManager()->GetId(name));
        return index < _model->GetParameterCount() ? index : -1;
    }

private:
    std::unique_ptr<CubismMotionManager> ambient;
    int gazeIndices[6] = {};
    void addGaze(int axis, float value) {
        if (gazeIndices[axis] >= 0) _model->AddParameterValue(gazeIndices[axis], value);
    }
};

id<MTLTexture> Texture(NSData *data, id<MTLDevice> device) {
    if (!data.length) return nil;
    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data, nullptr);
    if (!source) return nil;
    CGImageRef image = CGImageSourceCreateImageAtIndex(source, 0, nullptr);
    CFRelease(source);
    if (!image) return nil;

    size_t width = CGImageGetWidth(image), height = CGImageGetHeight(image);
    if (width == 0 || height == 0 || width > 8192 || height > 8192) {
        CGImageRelease(image);
        return nil;
    }
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceRGB();
    CGContextRef context = CGBitmapContextCreate(nullptr, width, height, 8, width * 4, colorSpace,
                                                 kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(colorSpace);
    if (!context) {
        CGImageRelease(image);
        return nil;
    }
    CGContextDrawImage(context, CGRectMake(0, 0, width, height), image);
    CGImageRelease(image);

    MTLTextureDescriptor *descriptor = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                          width:width height:height mipmapped:NO];
    descriptor.usage = MTLTextureUsageShaderRead;
    id<MTLTexture> texture = [device newTextureWithDescriptor:descriptor];
    [texture replaceRegion:MTLRegionMake2D(0, 0, width, height)
               mipmapLevel:0 withBytes:CGBitmapContextGetData(context) bytesPerRow:width * 4];
    CGContextRelease(context);
    return texture;
}

bool ContainsTriangle(CGPoint p, const csmFloat32 *v, int a, int b, int c) {
    auto side = [p, v](int first, int second) {
        return (v[second * 2] - v[first * 2]) * (p.y - v[first * 2 + 1])
            - (v[second * 2 + 1] - v[first * 2 + 1]) * (p.x - v[first * 2]);
    };
    double area = (v[b * 2] - v[a * 2]) * (v[c * 2 + 1] - v[a * 2 + 1])
        - (v[b * 2 + 1] - v[a * 2 + 1]) * (v[c * 2] - v[a * 2]);
    if (fabs(area) < 1e-8) return false;
    double ab = side(a, b), bc = side(b, c), ca = side(c, a);
    return area > 0 ? ab >= 0 && bc >= 0 && ca >= 0 : ab <= 0 && bc <= 0 && ca <= 0;
}
}
#endif

@implementation HELive2DRenderer {
#if HE_CUBISM_NATIVE
    std::unique_ptr<Model> _model;
    std::unique_ptr<CubismModelSettingJson> _settings;
    NSDictionary<NSString *, NSData *> *_files;
    NSMutableArray<id<MTLTexture>> *_textures;
    id<MTLCommandQueue> _queue;
    dispatch_semaphore_t _inFlight;
    CGSize _renderSize;
    CGFloat _zoom;
    CGPoint _offset;
    CGPoint _framing;
    CGFloat _rootScale;
    int _headDrawable;
#endif
}

+ (BOOL)isAvailable {
#if HE_CUBISM_NATIVE
    if (@available(iOS 26.2, *)) {
        return [[NSBundle mainBundle] URLForResource:@"MetalShaders" withExtension:@"metallib"
                                      subdirectory:@"FrameworkMetallibs"] != nil;
    }
#endif
    return NO;
}

- (instancetype)initWithModelJSON:(NSData *)modelJSON files:(NSDictionary<NSString *, NSData *> *)files
                           device:(id<MTLDevice>)device error:(NSError **)error {
    self = [super init];
    if (!self) return nil;
#if HE_CUBISM_NATIVE
    if ([self.class isAvailable] && [self loadModelJSON:modelJSON files:files device:device]) return self;
#endif
    if (error) *error = [NSError errorWithDomain:@"HELive2D" code:1 userInfo:@{
        NSLocalizedDescriptionKey: @"无法在此设备载入 Live2D 模型。"
    }];
    return nil;
}

#if HE_CUBISM_NATIVE
- (BOOL)loadModelJSON:(NSData *)json files:(NSDictionary<NSString *, NSData *> *)files device:(id<MTLDevice>)device {
    static Allocator allocator;
    static CubismFramework::Option options{};
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        options.LoggingLevel = CubismFramework::Option::LogLevel_Off;
        CubismFramework::StartUp(&allocator, &options);
        CubismFramework::Initialize();
    });
    if (!CubismFramework::IsInitialized()) return NO;
    CubismRenderer_Metal::SetConstantSettings(device);

    _settings = std::make_unique<CubismModelSettingJson>(Bytes(json), static_cast<csmSizeInt>(json.length));
    _model = std::make_unique<Model>();
    NSData *moc = files[@(_settings->GetModelFileName())];
    if (!moc.length) return NO;
    _model->LoadModel(Bytes(moc), static_cast<csmSizeInt>(moc.length), true);
    if (!_model->GetModel()) return NO;
    _model->GetModel()->SaveParameters();
    _model->bindGaze();
    _headDrawable = -1;
    for (int i = 0; i < _settings->GetHitAreasCount(); ++i) {
        if (strcmp(_settings->GetHitAreaName(i), "touch_head") == 0) {
            _headDrawable = _model->GetModel()->GetDrawableIndex(_settings->GetHitAreaId(i));
            break;
        }
    }

    NSData *physics = files[@(_settings->GetPhysicsFileName())];
    if (physics.length) _model->LoadPhysics(Bytes(physics), static_cast<csmSizeInt>(physics.length));
    NSData *pose = files[@(_settings->GetPoseFileName())];
    if (pose.length) _model->LoadPose(Bytes(pose), static_cast<csmSizeInt>(pose.length));

    NSMutableDictionary<NSString *, NSData *> *motions = [NSMutableDictionary dictionary];
    for (int groupIndex = 0; groupIndex < _settings->GetMotionGroupCount(); ++groupIndex) {
        const char *group = _settings->GetMotionGroupName(groupIndex);
        for (int index = 0; index < _settings->GetMotionCount(group); ++index) {
            NSString *path = @(_settings->GetMotionFileName(group, index));
            motions[path] = files[path];
        }
    }
    _files = motions;
    if (_settings->GetMotionCount("effect") > 0) {
        _model->startAmbient(files[@(_settings->GetMotionFileName("effect", 0))]);
    }
    _zoom = 1;
    _inFlight = dispatch_semaphore_create(1);
    _queue = [device newCommandQueue];
    if (!_queue) return NO;

    _textures = [NSMutableArray array];
    for (int i = 0; i < _settings->GetTextureCount(); ++i) {
        id<MTLTexture> texture = Texture(files[@(_settings->GetTextureFileName(i))], device);
        if (!texture) return NO;
        [_textures addObject:texture];
    }
    return _textures.count != 0;
}

- (CubismMatrix44)matrixForSize:(CGSize)size {
    auto *model = _model->GetModel();
    double unit = _rootScale > 0 ? size.height * _rootScale / 750
        : std::min(size.width / model->GetCanvasWidth(), size.height / model->GetCanvasHeight());
    double framingScale = _rootScale > 0 ? size.height * _zoom / 750 : 0;
    CubismMatrix44 matrix;
    matrix.Scale(2 * unit * _zoom / size.width, 2 * unit * _zoom / size.height);
    matrix.Translate(2 * (_offset.x + _framing.x * framingScale) / size.width,
                     2 * (-_offset.y + _framing.y * framingScale) / size.height);
    return matrix;
}
#endif

- (BOOL)isMotionFinished {
#if HE_CUBISM_NATIVE
    return _model->finished();
#else
    return YES;
#endif
}

- (BOOL)playMotion:(NSString *)file loop:(BOOL)loop fadeIn:(float)fadeIn fadeOut:(float)fadeOut {
#if HE_CUBISM_NATIVE
    return _model->play(_files[file], loop, fadeIn, fadeOut);
#else
    return NO;
#endif
}

- (NSArray<NSString *> *)hitAreasAtPoint:(CGPoint)point inSize:(CGSize)size {
    NSMutableArray<NSString *> *hits = [NSMutableArray array];
#if HE_CUBISM_NATIVE
    if (size.width <= 0 || size.height <= 0) return hits;
    auto matrix = [self matrixForSize:size];
    CGPoint local = CGPointMake(matrix.InvertTransformX(2 * point.x / size.width - 1),
                               matrix.InvertTransformY(1 - 2 * point.y / size.height));
    CubismModel *model = _model->GetModel();
    std::vector<std::pair<int, int>> matches;
    for (int i = 0; i < _settings->GetHitAreasCount(); ++i) {
        int drawable = model->GetDrawableIndex(_settings->GetHitAreaId(i));
        if (drawable < 0) continue;
        const auto *vertices = model->GetDrawableVertices(drawable);
        const auto *indices = model->GetDrawableVertexIndices(drawable);
        int count = model->GetDrawableVertexIndexCount(drawable);
        for (int j = 0; j + 2 < count; j += 3) {
            if (ContainsTriangle(local, vertices, indices[j], indices[j + 1], indices[j + 2])) {
                matches.emplace_back(model->GetRenderOrders()[drawable], i);
                break;
            }
        }
    }
    std::stable_sort(matches.begin(), matches.end(), [](const auto &a, const auto &b) { return a.first > b.first; });
    for (const auto &match : matches) [hits addObject:@(_settings->GetHitAreaName(match.second))];
#endif
    return hits;
}

- (void)setGazeAtPoint:(CGPoint)point inSize:(CGSize)size {
#if HE_CUBISM_NATIVE
    if (size.width <= 0 || size.height <= 0) return;
    auto matrix = [self matrixForSize:size];
    CGPoint center = CGPointMake(size.width * 0.5, size.height * 0.5);
    auto *model = _model->GetModel();
    if (_headDrawable >= 0) {
        int count = model->GetDrawableVertexCount(_headDrawable);
        const auto *vertices = model->GetDrawableVertices(_headDrawable);
        if (count > 0 && vertices) {
            double x = 0, y = 0;
            for (int i = 0; i < count; ++i) {
                x += vertices[i * 2];
                y += vertices[i * 2 + 1];
            }
            CGPoint head = CGPointMake((matrix.TransformX(x / count) + 1) * size.width * 0.5,
                                       (1 - matrix.TransformY(y / count)) * size.height * 0.5);
            if (CGRectContainsPoint(CGRectMake(0, 0, size.width, size.height), head)) center = head;
        }
    }
    double radius = std::max(120.0, std::min(size.width, size.height) * 0.35);
    double x = (point.x - center.x) / radius, y = (center.y - point.y) / radius;
    double length = std::max(1.0, hypot(x, y));
    _model->SetDragging(x / length, y / length);
#endif
}

- (void)resetGaze {
#if HE_CUBISM_NATIVE
    _model->SetDragging(0, 0);
#endif
}

- (void)setFramingOffset:(CGPoint)offset rootScale:(CGFloat)scale {
#if HE_CUBISM_NATIVE
    _framing = offset;
    _rootScale = scale;
#endif
}

- (CGFloat)controllerScaleForSize:(CGSize)size {
#if HE_CUBISM_NATIVE
    double height = size.height;
    if (_rootScale <= 0) {
        auto *model = _model->GetModel();
        height = std::min(size.height, size.width * model->GetCanvasHeight() / model->GetCanvasWidth());
    }
    return 1920 / std::max(1.0, height * _zoom);
#else
    return 1;
#endif
}

- (void)setCameraZoom:(CGFloat)zoom offset:(CGPoint)offset {
#if HE_CUBISM_NATIVE
    _zoom = zoom;
    _offset = offset;
#endif
}

- (NSInteger)parameterIndex:(NSString *)name {
#if HE_CUBISM_NATIVE
    return _model->parameterIndex(name.UTF8String);
#else
    return -1;
#endif
}

- (float)parameterAtIndex:(NSInteger)index {
#if HE_CUBISM_NATIVE
    auto *model = _model->GetModel();
    if (index >= 0 && index < model->GetParameterCount()) return model->GetParameterValue((int)index);
#endif
    return 0;
}

- (void)setParameterAtIndex:(NSInteger)index value:(float)value {
#if HE_CUBISM_NATIVE
    auto *model = _model->GetModel();
    if (isfinite(value) && index >= 0 && index < model->GetParameterCount()) {
        model->SetParameterValue((int)index, value);
    }
#endif
}

- (NSInteger)parameterCount {
#if HE_CUBISM_NATIVE
    return _model->GetModel()->GetParameterCount();
#else
    return 0;
#endif
}

- (float)defaultParameterAtIndex:(NSInteger)index {
#if HE_CUBISM_NATIVE
    if (index >= 0 && index < self.parameterCount) return _model->GetModel()->GetParameterDefaultValue((int)index);
#endif
    return 0;
}

- (NSInteger)partCount {
#if HE_CUBISM_NATIVE
    return _model->GetModel()->GetPartCount();
#else
    return 0;
#endif
}

- (NSInteger)partIndex:(NSString *)name {
#if HE_CUBISM_NATIVE
    int index = _model->GetModel()->GetPartIndex(CubismFramework::GetIdManager()->GetId(name.UTF8String));
    if (index < self.partCount) return index;
#endif
    return -1;
}

- (float)partOpacityAtIndex:(NSInteger)index {
#if HE_CUBISM_NATIVE
    if (index >= 0 && index < self.partCount) return _model->GetModel()->GetPartOpacity((int)index);
#endif
    return 0;
}

- (void)setPartOpacityAtIndex:(NSInteger)index value:(float)value {
#if HE_CUBISM_NATIVE
    if (isfinite(value) && index >= 0 && index < self.partCount) _model->GetModel()->SetPartOpacity((int)index, value);
#endif
}

- (BOOL)drawInView:(MTKView *)view delta:(double)delta beforeMotion:(void (^)(void))beforeMotion
        afterMotion:(void (^)(void))afterMotion
        presented:(void (^)(CFTimeInterval))presented {
#if HE_CUBISM_NATIVE
    CGSize size = view.drawableSize;
    if (size.width < 1 || size.height < 1 || dispatch_semaphore_wait(_inFlight, DISPATCH_TIME_NOW) != 0) return NO;
    MTLRenderPassDescriptor *pass = view.currentRenderPassDescriptor;
    id<CAMetalDrawable> drawable = view.currentDrawable;
    id<MTLCommandBuffer> commands = [_queue commandBuffer];
    if (!pass || !drawable || !commands) {
        dispatch_semaphore_signal(_inFlight);
        return NO;
    }

    // Keep motion and inputs on the same clock as the displayed geometry.
    _model->advance(delta, beforeMotion, afterMotion);
    auto *renderer = _model->GetRenderer<CubismRenderer_Metal>();
    if (!renderer) {
        _model->CreateRenderer(size.width, size.height);
        renderer = _model->GetRenderer<CubismRenderer_Metal>();
        renderer->IsPremultipliedAlpha(true);
        for (NSUInteger i = 0; i < _textures.count; ++i) renderer->BindTexture((csmUint32)i, _textures[i]);
    }
    if (!CGSizeEqualToSize(_renderSize, size)) {
        _renderSize = size;
        renderer->SetRenderTargetSize(size.width, size.height);
        renderer->SetRenderViewport({0, 0, size.width, size.height, 0, 1});
    }

    auto *offscreen = CubismDeviceInfo_Metal::GetDeviceInfo(view.device)->GetOffscreenManager();
    offscreen->BeginFrameProcess();
    // Clear first, then keep the contents when the SDK switches between mask and color passes.
    [[commands renderCommandEncoderWithDescriptor:pass] endEncoding];
    pass.colorAttachments[0].loadAction = MTLLoadActionLoad;
    auto matrix = [self matrixForSize:view.bounds.size];
    renderer->SetMvpMatrix(&matrix);
    renderer->StartFrame(commands, pass);
    renderer->DrawModel();
    offscreen->EndFrameProcess();
    offscreen->ReleaseStaleRenderTextures();

#if !TARGET_OS_SIMULATOR
    [drawable addPresentedHandler:^(id<MTLDrawable> target) { presented(target.presentedTime); }];
#endif
    [commands addCompletedHandler:^(id<MTLCommandBuffer> buffer) {
        dispatch_semaphore_signal(self->_inFlight);
#if TARGET_OS_SIMULATOR
        if (buffer.status == MTLCommandBufferStatusCompleted) presented(CACurrentMediaTime());
#endif
    }];
    [commands presentDrawable:drawable];
    [commands commit];
    return YES;
#else
    return NO;
#endif
}
@end

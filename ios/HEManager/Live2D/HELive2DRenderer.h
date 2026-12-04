#import <Foundation/Foundation.h>
#import <MetalKit/MetalKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface HELive2DRenderer : NSObject

@property (class, nonatomic, readonly, getter=isAvailable) BOOL available;
@property (nonatomic, readonly, getter=isMotionFinished) BOOL motionFinished;

- (nullable instancetype)initWithModelJSON:(NSData *)modelJSON
                                    files:(NSDictionary<NSString *, NSData *> *)files
                                   device:(id<MTLDevice>)device
                                    error:(NSError **)error NS_SWIFT_NAME(init(modelJSON:files:device:));

- (BOOL)playMotion:(NSString *)file loop:(BOOL)loop fadeIn:(float)fadeIn fadeOut:(float)fadeOut
    NS_SWIFT_NAME(playMotion(_:loop:fadeIn:fadeOut:));

- (NSArray<NSString *> *)hitAreasAtPoint:(CGPoint)point inSize:(CGSize)size
    NS_SWIFT_NAME(hitAreas(at:in:));
- (void)setGazeAtPoint:(CGPoint)point inSize:(CGSize)size NS_SWIFT_NAME(setGaze(at:in:));
- (void)resetGaze;
- (void)setFramingOffset:(CGPoint)offset rootScale:(CGFloat)scale NS_SWIFT_NAME(setFraming(offset:rootScale:));
- (CGFloat)controllerScaleForSize:(CGSize)size NS_SWIFT_NAME(controllerScale(in:));
- (void)setCameraZoom:(CGFloat)zoom offset:(CGPoint)offset NS_SWIFT_NAME(setCamera(zoom:offset:));
@property (nonatomic, readonly) NSInteger parameterCount;
@property (nonatomic, readonly) NSInteger partCount;
- (float)defaultParameterAtIndex:(NSInteger)index NS_SWIFT_NAME(defaultParameter(at:));
- (NSInteger)partIndex:(NSString *)name;
- (float)partOpacityAtIndex:(NSInteger)index NS_SWIFT_NAME(partOpacity(at:));
- (void)setPartOpacityAtIndex:(NSInteger)index value:(float)value NS_SWIFT_NAME(setPartOpacity(at:value:));
- (NSInteger)parameterIndex:(NSString *)name;
- (float)parameterAtIndex:(NSInteger)index NS_SWIFT_NAME(parameter(at:));
- (void)setParameterAtIndex:(NSInteger)index value:(float)value NS_SWIFT_NAME(setParameter(at:value:));

- (BOOL)drawInView:(MTKView *)view delta:(double)delta
      beforeMotion:(void (^)(void))beforeMotion
       afterMotion:(void (^)(void))afterMotion
         presented:(void (^)(CFTimeInterval))presented
    NS_SWIFT_NAME(draw(in:delta:beforeMotion:afterMotion:presented:));

@end

NS_ASSUME_NONNULL_END

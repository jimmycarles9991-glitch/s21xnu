#import <Metal/Metal.h>
#import <Foundation/Foundation.h>
#include <assert.h>
#include "s21poster_sdr.h"
int main(void) {
    @autoreleasepool {
        MTLRenderPipelineDescriptor *original = [[MTLRenderPipelineDescriptor alloc] init];
        original.colorAttachments[0].pixelFormat = (MTLPixelFormat)555;
        original.colorAttachments[1].pixelFormat = MTLPixelFormatRGBA16Float;
        MTLRenderPipelineDescriptor *mapped = [original copy];
        for (unsigned i = 0; i < 8; ++i) {
            MTLPixelFormat f = mapped.colorAttachments[i].pixelFormat;
            mapped.colorAttachments[i].pixelFormat = (MTLPixelFormat)s21_poster_sdr_format(f);
        }
        assert(original.colorAttachments[0].pixelFormat == 555);
        assert(mapped.colorAttachments[0].pixelFormat == 81);
        assert(mapped.colorAttachments[1].pixelFormat == MTLPixelFormatRGBA16Float);
        assert(mapped.colorAttachments[2].pixelFormat == MTLPixelFormatInvalid);
        MTLTextureDescriptor *src = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:(MTLPixelFormat)555 width:64 height:64 mipmapped:NO];
        src.usage = MTLTextureUsageRenderTarget;
        MTLTextureDescriptor *dst = [src copy];
        dst.pixelFormat = (MTLPixelFormat)s21_poster_sdr_format(src.pixelFormat);
        assert(src.pixelFormat == 555 && dst.pixelFormat == 81);
        assert(dst.width == src.width && dst.height == src.height && dst.usage == src.usage);
    }
    return 0;
}

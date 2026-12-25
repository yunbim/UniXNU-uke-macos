#import <Cocoa/Cocoa.h>

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc < 2) {
            fprintf(stderr, "usage: make_icon <out.png>\n");
            return 2;
        }
        const NSInteger px = 1024;
        NSBitmapImageRep *rep = [[NSBitmapImageRep alloc]
            initWithBitmapDataPlanes:NULL pixelsWide:px pixelsHigh:px bitsPerSample:8
                      samplesPerPixel:4 hasAlpha:YES isPlanar:NO
                     colorSpaceName:NSCalibratedRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
        NSGraphicsContext *ctx = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
        [NSGraphicsContext saveGraphicsState];
        [NSGraphicsContext setCurrentContext:ctx];
        [[NSColor clearColor] setFill];
        NSRectFill(NSMakeRect(0, 0, px, px));

        NSRect tile = NSMakeRect(100, 100, 824, 824);
        NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:tile xRadius:185 yRadius:185];

        // Soft drop shadow.
        [NSGraphicsContext saveGraphicsState];
        NSShadow *shadow = [[NSShadow alloc] init];
        shadow.shadowBlurRadius = 30;
        shadow.shadowOffset = NSMakeSize(0, -16);
        shadow.shadowColor = [NSColor colorWithCalibratedWhite:0 alpha:0.38];
        [shadow set];
        [[NSColor colorWithCalibratedRed:0.10 green:0.13 blue:0.20 alpha:1.0] setFill];
        [path fill];
        [NSGraphicsContext restoreGraphicsState];

        // Deep blue-graphite gradient body.
        [path addClip];
        NSGradient *grad = [[NSGradient alloc]
            initWithStartingColor:[NSColor colorWithCalibratedRed:0.23 green:0.31 blue:0.47 alpha:1.0]
                       endingColor:[NSColor colorWithCalibratedRed:0.045 green:0.065 blue:0.115 alpha:1.0]];
        [grad drawInRect:tile angle:-90];

        // Subtle top highlight and rim.
        NSGradient *gloss = [[NSGradient alloc]
            initWithStartingColor:[NSColor colorWithCalibratedWhite:1 alpha:0.16]
                       endingColor:[NSColor colorWithCalibratedWhite:1 alpha:0.0]];
        [gloss drawInRect:NSMakeRect(100, 560, 824, 364) angle:-90];
        [[NSColor colorWithCalibratedWhite:1 alpha:0.16] setStroke];
        path.lineWidth = 5;
        [path stroke];

        // Power glyph: ring with a top gap and a rounded vertical bar.
        [[NSColor colorWithCalibratedWhite:1 alpha:0.98] setStroke];
        NSBezierPath *ring = [NSBezierPath bezierPath];
        [ring appendBezierPathWithArcWithCenter:NSMakePoint(512, 470) radius:190
                                      startAngle:116 endAngle:424 clockwise:NO];
        ring.lineWidth = 76;
        ring.lineCapStyle = NSLineCapStyleRound;
        [ring stroke];

        NSBezierPath *bar = [NSBezierPath bezierPath];
        [bar moveToPoint:NSMakePoint(512, 420)];
        [bar lineToPoint:NSMakePoint(512, 720)];
        bar.lineWidth = 76;
        bar.lineCapStyle = NSLineCapStyleRound;
        [bar stroke];

        [NSGraphicsContext restoreGraphicsState];

        NSData *png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
        if (!png || ![png writeToFile:[NSString stringWithUTF8String:argv[1]] atomically:YES]) {
            fprintf(stderr, "failed to write %s\n", argv[1]);
            return 1;
        }
        return 0;
    }
}

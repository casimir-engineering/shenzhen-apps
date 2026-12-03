// Tool sizes in proportion to the picture (SPDFMacAnnotatePaletteSupport.h, "Sizes"): the brushes', pencil's and
// erasers' size, the pen's and arrows' width and the shapes' outline are remembered as on a picture 1000 pixels on its
// long side and drawn on a larger picture or canvas in proportion, so a line keeps the same share of any picture
// instead of a 2 px pen vanishing on a 50 MP photo. On PDFs they stay points. The text box's size is a font size in
// points everywhere and stays as it is.
//
// Pen and arrow widths are one remembered number on PDFs and pictures alike, so Fill & Sign's Thin, Medium (the
// default) and Thick (1, 2 and 4) are the presets on both: points on a page, and on a picture half as much again as
// the other sizes, so a picture fitted in the window shows them about as thick as a page fitted in it does (13, 26
// and 52 px on a 50 MP photo, 6, 12 and 24 px on a 12 MP one, 1.5, 3 and 6 px at 1000 px, 1, 2 and 4 px up to 667).
#import "SPDFMacAnnotatePaletteSupport.h"

static const double kReferenceSide = 1000, kMostScale = 16, kWidthScale = 1.5;

double SPDFAnnotateSizeScale(SPDFMacAnnotateSession* session) {
    spdf_paint_doc* doc = session && session.kind != SPDFAnnotateDocumentPDF ? session.canvas : NULL;
    int width = 0, height = 0;
    if (doc) spdf_paint_size(doc, &width, &height);
    if (!doc || MAX(width, height) <= 0) return 0;  // a PDF: points
    return MIN(kMostScale, MAX(width, height) / kReferenceSide);
}

typedef NS_ENUM(NSInteger, SPDFSizeKind) { SPDFSizeNone, SPDFSizeSize, SPDFSizeWidth, SPDFSizeOutline };

static SPDFSizeKind SPDFSizeKindOf(NSString* tool) {
    if ([tool isEqual:@"pen"] || [tool isEqual:@"arrow"]) return SPDFSizeWidth;
    if ([tool isEqual:@"shape"]) return SPDFSizeOutline;
    if ([tool isEqual:@"pencil"] || [tool isEqual:@"eraser"] || SPDFAnnotateBrushIndex(tool) > 0) return SPDFSizeSize;
    return SPDFSizeNone;
}

// Canvas units per remembered unit for this tool (SPDFAnnotateSizeScale's 0 is a PDF: 1).
static double SPDFToolScale(NSString* tool, double scale) {
    if (scale <= 0) return 1;
    double factor = SPDFSizeKindOf(tool) == SPDFSizeWidth ? kWidthScale : 1;
    return MAX(1.0, scale * factor);
}

static double SPDFStoredSize(NSString* tool, NSDictionary* o) {
    switch (SPDFSizeKindOf(tool)) {
        case SPDFSizeSize: return [o[@"size"] doubleValue];
        case SPDFSizeWidth: return [o[@"width"] doubleValue];
        case SPDFSizeOutline:
            return [o[@"outline"] isKindOfClass:[NSDictionary class]] ? [o[@"outline"][@"width"] doubleValue] : 0;
        case SPDFSizeNone: return 0;
    }
    return 0;
}

static double SPDFDrawnSize(double stored, double scale) {
    if (scale == 1) return stored;
    double size = stored * scale;
    return size < 10 ? round(size * 2) / 2 : round(size);  // as the palette shows it
}

double SPDFAnnotateToolSize(NSString* tool, double scale) {
    double stored = SPDFStoredSize(tool, SPDFAnnotateToolOptions(tool));
    return stored > 0 ? SPDFDrawnSize(stored, SPDFToolScale(tool, scale)) : 0;
}

NSDictionary* SPDFAnnotateSizeOptions(NSString* tool, double size, double scale) {
    scale = SPDFToolScale(tool, scale);
    NSNumber* stored = @(scale == 1 ? size : size / scale);
    switch (SPDFSizeKindOf(tool)) {
        case SPDFSizeSize: return @{@"size" : stored};
        case SPDFSizeWidth: return @{@"width" : stored};
        case SPDFSizeOutline: return @{@"outline" : @{@"width" : stored}};
        case SPDFSizeNone: return @{};
    }
    return @{};
}

NSDictionary* SPDFAnnotateDrawnToolOptions(NSString* tool, double scale) {
    NSDictionary* options = SPDFAnnotateToolOptions(tool);
    double size = SPDFAnnotateToolSize(tool, scale);
    if (SPDFToolScale(tool, scale) == 1 || size <= 0) return options;
    NSMutableDictionary* drawn = [options mutableCopy];
    NSDictionary* sized = SPDFAnnotateSizeOptions(tool, size, 0);
    for (NSString* key in sized) {
        if ([sized[key] isKindOfClass:[NSDictionary class]] && [drawn[key] isKindOfClass:[NSDictionary class]]) {
            NSMutableDictionary* nested = [drawn[key] mutableCopy];
            [nested addEntriesFromDictionary:sized[key]];
            drawn[key] = nested;
        } else {
            drawn[key] = sized[key];
        }
    }
    return drawn;
}

BOOL SPDFAnnotateSizeRange(NSString* tool, double scale, double* low, double* high) {
    SPDFSizeKind kind = SPDFSizeKindOf(tool);
    if (kind == SPDFSizeNone) return NO;
    BOOL pencil = [tool isEqual:@"pencil"], eraser = [tool isEqual:@"eraser"];
    *low = eraser ? 4 : kind == SPDFSizeWidth ? 0.5 : 1;  // the finest stays fine on any picture
    double most = pencil || kind == SPDFSizeWidth ? 20 : kind == SPDFSizeOutline ? 50 : 100;
    *high = round(most * SPDFToolScale(tool, scale));
    return YES;
}

double SPDFAnnotateSizeStep(NSString* tool, double scale) {
    return MAX(1.0, round(SPDFToolScale(tool, scale)));
}

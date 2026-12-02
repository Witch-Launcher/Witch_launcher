#import "Skin3DView.h"
#import <SceneKit/SceneKit.h>
#import <QuartzCore/QuartzCore.h>

#pragma mark - Skin texture helpers
//
// The texture normalization rules below are a native port of
// skinview-utils (MIT, https://github.com/bs-community/skinview3d):
//   - HD skins scale every UV rect by width / 64
//   - legacy 64x32 skins are expanded to 64x64 by mirroring the right limbs
//   - fully opaque skins must not render the outer layer
//   - slim skins are detected from the unused right/left arm pixels
//
// Skin UV regions (64x64), in pixels. Verified against the default
// Steve/Alex textures and the community skin spec:
//   rows 0-15 : head    | 16-31: right leg / body / right arm
//   rows 32-47: outer   | 48-63: left leg / left arm
typedef struct { CGRect front, right, back, left, top, bottom; } WitchFaceSet;

typedef struct {
    CGFloat scale;
    BOOL slim;
    BOOL opaque;
} WitchSkinInfo;

// SCNBox material order (verified on macOS SceneKit): +z, +x, -z, -x, +y, -y
static const WitchFaceSet kHeadFaces   = {{8, 8, 8, 8},  {0, 8, 8, 8},  {24, 8, 8, 8}, {16, 8, 8, 8}, {8, 0, 8, 8},  {16, 0, 8, 8}};
static const WitchFaceSet kBodyFaces   = {{20, 20, 8, 12}, {16, 20, 4, 12}, {32, 20, 8, 12}, {28, 20, 4, 12}, {20, 16, 8, 4}, {28, 16, 8, 4}};
static const WitchFaceSet kRLegFaces   = {{4, 20, 4, 12},  {0, 20, 4, 12},  {12, 20, 4, 12}, {8, 20, 4, 12},  {4, 16, 4, 4},  {8, 16, 4, 4}};
static const WitchFaceSet kLLegFaces   = {{20, 52, 4, 12}, {16, 52, 4, 12}, {28, 52, 4, 12}, {24, 52, 4, 12}, {20, 48, 4, 4}, {24, 48, 4, 4}};
static const WitchFaceSet kHeadFacesO  = {{40, 8, 8, 8},  {32, 8, 8, 8},  {56, 8, 8, 8}, {48, 8, 8, 8}, {40, 0, 8, 8}, {48, 0, 8, 8}};
static const WitchFaceSet kBodyFacesO  = {{20, 36, 8, 12}, {16, 36, 4, 12}, {32, 36, 8, 12}, {28, 36, 4, 12}, {20, 32, 8, 4}, {28, 32, 8, 4}};
static const WitchFaceSet kRLegFacesO  = {{4, 36, 4, 12},  {0, 36, 4, 12},  {12, 36, 4, 12}, {8, 36, 4, 12},  {4, 32, 4, 4},  {8, 32, 4, 4}};
static const WitchFaceSet kLLegFacesO  = {{4, 52, 4, 12},  {0, 52, 4, 12},  {12, 52, 4, 12}, {8, 52, 4, 12},  {4, 48, 4, 4},  {8, 48, 4, 4}};

static const CGFloat kCapeDefaultAngle = M_PI * 0.06;

// Arm UVs depend on the model (4 px vs. 3 px wide front/back faces) and on
// the side. The two unused columns are exactly what slim detection samples.
static WitchFaceSet WitchArmFaces(BOOL left, BOOL outer, BOOL slim) {
    CGFloat w = slim ? 3.0 : 4.0;
    CGFloat topV = outer ? 32.0 : 16.0;
    CGFloat sideV = outer ? 36.0 : 20.0;
    if (!left) {
        return (WitchFaceSet){
            .front  = {44, sideV, w, 12},
            .right  = {40, sideV, 4, 12},
            .back   = {48 + w, sideV, w, 12},
            .left   = {44 + w, sideV, 4, 12},
            .top    = {44, topV, w, 4},
            .bottom = {44 + w, topV, w, 4},
        };
    }
    if (!outer) {
        return (WitchFaceSet){
            .front  = {36, 52, w, 12},
            .right  = {32, 52, 4, 12},
            .back   = {40 + w, 52, w, 12},
            .left   = {36 + w, 52, 4, 12},
            .top    = {36, 48, w, 4},
            .bottom = {36 + w, 48, w, 4},
        };
    }
    return (WitchFaceSet){
        .front  = {52, 52, w, 12},
        .right  = {48, 52, 4, 12},
        .back   = {56 + w, 52, w, 12},
        .left   = {52 + w, 52, 4, 12},
        .top    = {52, 48, w, 4},
        .bottom = {52 + w, 48, w, 4},
    };
}

static CGContextRef WitchCreateBitmapContext(size_t width, size_t height) {
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(NULL, width, height, 8, width * 4, space,
        (CGBitmapInfo)kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(space);
    return ctx;
}

static BOOL WitchImageIsOpaque(CGImageRef image) {
    size_t width = CGImageGetWidth(image);
    size_t height = CGImageGetHeight(image);
    if (width == 0 || height == 0) return NO;
    CGContextRef ctx = WitchCreateBitmapContext(width, height);
    if (!ctx) return NO;
    CGContextSetInterpolationQuality(ctx, kCGInterpolationNone);
    CGContextDrawImage(ctx, CGRectMake(0, 0, width, height), image);
    const uint8_t *data = CGBitmapContextGetData(ctx);
    size_t stride = CGBitmapContextGetBytesPerRow(ctx);
    BOOL opaque = YES;
    for (size_t y = 0; y < height && opaque; y++) {
        const uint8_t *row = data + y * stride;
        for (size_t x = 0; x < width; x++) {
            if (row[x * 4 + 3] != 255) { opaque = NO; break; }
        }
    }
    CGContextRelease(ctx);
    return opaque;
}

static void WitchRegionFlags(CGImageRef image, CGRect unitRect, CGFloat scale,
                             BOOL *hasTransparency, BOOL *allBlack, BOOL *allWhite) {
    *hasTransparency = YES;
    *allBlack = NO;
    *allWhite = NO;
    CGRect rect = CGRectMake(unitRect.origin.x * scale, unitRect.origin.y * scale,
                             unitRect.size.width * scale, unitRect.size.height * scale);
    size_t width = (size_t)MAX(1.0, CGRectGetWidth(rect));
    size_t height = (size_t)MAX(1.0, CGRectGetHeight(rect));
    CGImageRef part = CGImageCreateWithImageInRect(image, rect);
    if (!part) return;
    CGContextRef ctx = WitchCreateBitmapContext(width, height);
    if (!ctx) {
        CGImageRelease(part);
        return;
    }
    CGContextSetInterpolationQuality(ctx, kCGInterpolationNone);
    CGContextDrawImage(ctx, CGRectMake(0, 0, width, height), part);
    CGImageRelease(part);

    const uint8_t *data = CGBitmapContextGetData(ctx);
    size_t stride = CGBitmapContextGetBytesPerRow(ctx);
    BOOL transparent = NO;
    BOOL black = YES;
    BOOL white = YES;
    for (size_t y = 0; y < height; y++) {
        const uint8_t *row = data + y * stride;
        for (size_t x = 0; x < width; x++) {
            const uint8_t *px = row + x * 4;
            uint8_t r = px[0], g = px[1], b = px[2], a = px[3];
            if (a != 255) transparent = YES;
            if (!(a == 255 && r == 0 && g == 0 && b == 0)) black = NO;
            if (!(a == 255 && r == 255 && g == 255 && b == 255)) white = NO;
        }
    }
    CGContextRelease(ctx);
    *hasTransparency = transparent;
    *allBlack = black;
    *allWhite = white;
}

// skinview-utils: a skin is slim when any of the four unused arm areas is
// transparent, or when all four are pure black / pure white.
static BOOL WitchInferSlim(CGImageRef image, CGFloat scale) {
    CGRect areas[4] = {
        {50, 16, 2, 4},
        {54, 20, 2, 12},
        {42, 48, 2, 4},
        {46, 52, 2, 12},
    };
    BOOL anyTransparent = NO;
    BOOL allBlack = YES;
    BOOL allWhite = YES;
    for (int i = 0; i < 4; i++) {
        BOOL transparent, black, white;
        WitchRegionFlags(image, areas[i], scale, &transparent, &black, &white);
        if (transparent) anyTransparent = YES;
        if (!black) allBlack = NO;
        if (!white) allWhite = NO;
    }
    return anyTransparent || allBlack || allWhite;
}

static UIImage *WitchNormalizeSkin(UIImage *image, WitchSkinInfo *info) {
    if (!image) return nil;
    CGImageRef src = image.CGImage;
    if (!src) return nil;
    size_t width = CGImageGetWidth(src);
    size_t height = CGImageGetHeight(src);
    if (width == 0 || height == 0 || width % 64 != 0) return nil;

    BOOL legacy = (width == height * 2);
    BOOL modern = (width == height);
    if (!legacy && !modern) return nil;

    CGFloat scale = (CGFloat)width / 64.0;
    info->scale = scale;
    info->opaque = WitchImageIsOpaque(src);

    size_t outWidth = width;
    size_t outHeight = legacy ? width : height;
    CGContextRef ctx = WitchCreateBitmapContext(outWidth, outHeight);
    if (!ctx) return nil;
    CGContextSetInterpolationQuality(ctx, kCGInterpolationNone);
    CGContextClearRect(ctx, CGRectMake(0, 0, outWidth, outHeight));

    if (legacy) {
        // Keep the 64x32 texture in the top half, then mirror the right leg
        // and right arm into the left-side atlas entries.
        CGContextDrawImage(ctx, CGRectMake(0, outHeight - height, width, height), src);
        static const int copies[12][6] = {
            {4, 16, 4, 4, 20, 48},   // top leg
            {8, 16, 4, 4, 24, 48},   // bottom leg
            {0, 20, 4, 12, 24, 52},  // outer leg
            {4, 20, 4, 12, 20, 52},  // front leg
            {8, 20, 4, 12, 16, 52},  // inner leg
            {12, 20, 4, 12, 28, 52}, // back leg
            {44, 16, 4, 4, 36, 48},  // top arm
            {48, 16, 4, 4, 40, 48},  // bottom arm
            {40, 20, 4, 12, 40, 52}, // outer arm
            {44, 20, 4, 12, 36, 52}, // front arm
            {48, 20, 4, 12, 32, 52}, // inner arm
            {52, 20, 4, 12, 44, 52}, // back arm
        };
        for (int i = 0; i < 12; i++) {
            CGRect srcRect = CGRectMake(copies[i][0] * scale, copies[i][1] * scale,
                                        copies[i][2] * scale, copies[i][3] * scale);
            CGImageRef part = CGImageCreateWithImageInRect(src, srcRect);
            if (!part) continue;
            CGRect dst = CGRectMake(copies[i][4] * scale,
                                    outHeight - (copies[i][5] + copies[i][3]) * scale,
                                    copies[i][2] * scale, copies[i][3] * scale);
            CGContextSaveGState(ctx);
            CGContextTranslateCTM(ctx, CGRectGetMaxX(dst), CGRectGetMinY(dst));
            CGContextScaleCTM(ctx, -1, 1);
            CGContextDrawImage(ctx, CGRectMake(0, 0, CGRectGetWidth(dst), CGRectGetHeight(dst)), part);
            CGContextRestoreGState(ctx);
            CGImageRelease(part);
        }
    } else {
        CGContextDrawImage(ctx, CGRectMake(0, 0, width, height), src);
    }

    CGImageRef out = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    if (!out) return nil;
    info->slim = legacy ? NO : WitchInferSlim(out, scale);
    UIImage *normalized = [UIImage imageWithCGImage:out scale:1.0 orientation:UIImageOrientationUp];
    CGImageRelease(out);
    return normalized;
}

static UIImage *WitchNormalizeCape(UIImage *image) {
    if (!image) return nil;
    CGImageRef src = image.CGImage;
    if (!src) return nil;
    size_t width = CGImageGetWidth(src);
    size_t height = CGImageGetHeight(src);
    if (width == 0 || height == 0) return nil;
    BOOL valid = width == height * 2 ||
                 (CGFloat)width * 17 == (CGFloat)height * 22 ||
                 (CGFloat)width * 11 == (CGFloat)height * 23;
    if (!valid) return nil;
    return [UIImage imageWithCGImage:src scale:1.0 orientation:UIImageOrientationUp];
}

#pragma mark - Mesh helpers
//
// Box meshes for the base skin and the inflated second layer. Vanilla renders
// the hat/jacket/sleeve/pants layer as a slightly larger copy of each body
// box with the same atlas rectangles stretched over it, not as per-pixel
// voxels. Inflating each side by 0.5 px (head) or 0.25 px (body, arms, legs)
// keeps the overlay clearly outside the base box without letting neighbouring
// parts intersect each other.

typedef struct { float x, y, z; } WitchVec3;

static inline WitchVec3 WitchV3(float x, float y, float z) {
    return (WitchVec3){x, y, z};
}
static inline WitchVec3 WitchVAdd(WitchVec3 a, WitchVec3 b) {
    return WitchV3(a.x + b.x, a.y + b.y, a.z + b.z);
}
static inline WitchVec3 WitchVScale(WitchVec3 a, float s) {
    return WitchV3(a.x * s, a.y * s, a.z * s);
}

typedef struct {
    CGRect rect;
    float ox, oy, oz;
    float ux, uy, uz;
    float vx, vy, vz;
    float nx, ny, nz;
} WitchLayerFace;

typedef struct {
    float *positions;
    float *normals;
    float *uvs;
    uint32_t *indices;
    size_t vertexCount;
    size_t vertexCapacity;
    size_t indexCount;
    size_t indexCapacity;
} WitchMeshBuilder;

static void WitchMeshFree(WitchMeshBuilder *mesh) {
    free(mesh->positions);
    free(mesh->normals);
    free(mesh->uvs);
    free(mesh->indices);
    memset(mesh, 0, sizeof(*mesh));
}

static BOOL WitchMeshReserve(WitchMeshBuilder *mesh, size_t extraVertices, size_t extraIndices) {
    size_t neededVertices = mesh->vertexCount + extraVertices;
    if (neededVertices > mesh->vertexCapacity) {
        size_t capacity = mesh->vertexCapacity ? mesh->vertexCapacity : 2048;
        while (capacity < neededVertices) capacity *= 2;
        float *positions = malloc(capacity * 3 * sizeof(float));
        float *normals = malloc(capacity * 3 * sizeof(float));
        float *uvs = malloc(capacity * 2 * sizeof(float));
        if (!positions || !normals || !uvs) {
            free(positions);
            free(normals);
            free(uvs);
            return NO;
        }
        if (mesh->vertexCount > 0) {
            memcpy(positions, mesh->positions, mesh->vertexCount * 3 * sizeof(float));
            memcpy(normals, mesh->normals, mesh->vertexCount * 3 * sizeof(float));
            memcpy(uvs, mesh->uvs, mesh->vertexCount * 2 * sizeof(float));
        }
        free(mesh->positions);
        free(mesh->normals);
        free(mesh->uvs);
        mesh->positions = positions;
        mesh->normals = normals;
        mesh->uvs = uvs;
        mesh->vertexCapacity = capacity;
    }

    size_t neededIndices = mesh->indexCount + extraIndices;
    if (neededIndices > mesh->indexCapacity) {
        size_t capacity = mesh->indexCapacity ? mesh->indexCapacity : 4096;
        while (capacity < neededIndices) capacity *= 2;
        uint32_t *indices = malloc(capacity * sizeof(uint32_t));
        if (!indices) return NO;
        if (mesh->indexCount > 0) {
            memcpy(indices, mesh->indices, mesh->indexCount * sizeof(uint32_t));
        }
        free(mesh->indices);
        mesh->indices = indices;
        mesh->indexCapacity = capacity;
    }
    return YES;
}

static void WitchMeshStoreVertex(WitchMeshBuilder *mesh, WitchVec3 position,
                                 WitchVec3 normal, float u, float v) {
    size_t i = mesh->vertexCount++;
    mesh->positions[i * 3 + 0] = position.x;
    mesh->positions[i * 3 + 1] = position.y;
    mesh->positions[i * 3 + 2] = position.z;
    mesh->normals[i * 3 + 0] = normal.x;
    mesh->normals[i * 3 + 1] = normal.y;
    mesh->normals[i * 3 + 2] = normal.z;
    mesh->uvs[i * 2 + 0] = u;
    mesh->uvs[i * 2 + 1] = v;
}

static void WitchMeshAddQuad(WitchMeshBuilder *mesh,
                             WitchVec3 a, WitchVec3 b, WitchVec3 c, WitchVec3 d,
                             WitchVec3 normal,
                             float au, float av, float bu, float bv,
                             float cu, float cv, float du, float dv) {
    if (!WitchMeshReserve(mesh, 4, 6)) return;
    uint32_t base = (uint32_t)mesh->vertexCount;
    WitchMeshStoreVertex(mesh, a, normal, au, av);
    WitchMeshStoreVertex(mesh, b, normal, bu, bv);
    WitchMeshStoreVertex(mesh, c, normal, cu, cv);
    WitchMeshStoreVertex(mesh, d, normal, du, dv);
    mesh->indices[mesh->indexCount++] = base + 0;
    mesh->indices[mesh->indexCount++] = base + 1;
    mesh->indices[mesh->indexCount++] = base + 2;
    mesh->indices[mesh->indexCount++] = base + 0;
    mesh->indices[mesh->indexCount++] = base + 2;
    mesh->indices[mesh->indexCount++] = base + 3;
}

static SCNGeometry *WitchMeshCreateGeometry(WitchMeshBuilder *mesh, UIImage *texture, BOOL alphaCutout) {
    if (mesh->indexCount == 0 || mesh->vertexCount == 0) return nil;
    NSData *positionData = [NSData dataWithBytes:mesh->positions
                                          length:mesh->vertexCount * 3 * sizeof(float)];
    NSData *normalData = [NSData dataWithBytes:mesh->normals
                                        length:mesh->vertexCount * 3 * sizeof(float)];
    NSData *uvData = [NSData dataWithBytes:mesh->uvs
                                    length:mesh->vertexCount * 2 * sizeof(float)];
    NSData *indexData = [NSData dataWithBytes:mesh->indices
                                       length:mesh->indexCount * sizeof(uint32_t)];

    SCNGeometrySource *positions = [SCNGeometrySource geometrySourceWithData:positionData
                                                                    semantic:SCNGeometrySourceSemanticVertex
                                                                 vectorCount:(NSInteger)mesh->vertexCount
                                                             floatComponents:YES
                                                         componentsPerVector:3
                                                           bytesPerComponent:sizeof(float)
                                                                  dataOffset:0
                                                                  dataStride:3 * sizeof(float)];
    SCNGeometrySource *normals = [SCNGeometrySource geometrySourceWithData:normalData
                                                                  semantic:SCNGeometrySourceSemanticNormal
                                                               vectorCount:(NSInteger)mesh->vertexCount
                                                           floatComponents:YES
                                                       componentsPerVector:3
                                                         bytesPerComponent:sizeof(float)
                                                                dataOffset:0
                                                                dataStride:3 * sizeof(float)];
    SCNGeometrySource *texcoords = [SCNGeometrySource geometrySourceWithData:uvData
                                                                    semantic:SCNGeometrySourceSemanticTexcoord
                                                                 vectorCount:(NSInteger)mesh->vertexCount
                                                             floatComponents:YES
                                                         componentsPerVector:2
                                                           bytesPerComponent:sizeof(float)
                                                                  dataOffset:0
                                                                  dataStride:2 * sizeof(float)];
    SCNGeometryElement *element = [SCNGeometryElement geometryElementWithData:indexData
                                                                primitiveType:SCNGeometryPrimitiveTypeTriangles
                                                               primitiveCount:(NSInteger)(mesh->indexCount / 3)
                                                                bytesPerIndex:sizeof(uint32_t)];
    SCNGeometry *geometry = [SCNGeometry geometryWithSources:@[positions, normals, texcoords]
                                                    elements:@[element]];

    SCNMaterial *material = [SCNMaterial material];
    material.diffuse.contents = texture;
    material.diffuse.magnificationFilter = SCNFilterModeNearest;
    material.diffuse.minificationFilter = SCNFilterModeNearest;
    material.diffuse.wrapS = SCNWrapModeClamp;
    material.diffuse.wrapT = SCNWrapModeClamp;
    material.lightingModelName = SCNLightingModelBlinn;
    material.specular.contents = [UIColor colorWithWhite:0.05 alpha:1.0];
    material.writesToDepthBuffer = YES;
    material.doubleSided = NO;
    if (alphaCutout) {
        // Keep the overlay on the opaque pipeline so depth sorting stays
        // stable, then drop the transparent atlas pixels per fragment.
        material.transparency = 1.0;
        material.shaderModifiers = @{
            SCNShaderModifierEntryPointFragment:
                @"if (_output.color.a < 0.5) { discard_fragment(); }"
        };
    }
    geometry.materials = @[material];
    return geometry;
}

// Face frames for a Minecraft-style box. Each face has an origin at its
// top-left corner in world space, a u axis (texture left→right) and a v axis
// (texture top→bottom). The texture atlas convention is top-left origin; all
// windings below use the outward normal.
static void WitchMakeLayerFaces(CGFloat partWidth, CGFloat partHeight, CGFloat partDepth,
                                WitchFaceSet faces, WitchLayerFace definitions[6]) {
    float w = (float)partWidth, h = (float)partHeight, d = (float)partDepth;
    memset(definitions, 0, 6 * sizeof(*definitions));
    definitions[0] = (WitchLayerFace){
        .rect = faces.front, .ox = -w / 2, .oy = h / 2, .oz = d / 2,
        .ux = 1, .vy = -1, .nz = 1,
    };
    definitions[1] = (WitchLayerFace){
        .rect = faces.right, .ox = -w / 2, .oy = h / 2, .oz = -d / 2,
        .uz = 1, .vy = -1, .nx = -1,
    };
    definitions[2] = (WitchLayerFace){
        .rect = faces.back, .ox = w / 2, .oy = h / 2, .oz = -d / 2,
        .ux = -1, .vy = -1, .nz = -1,
    };
    definitions[3] = (WitchLayerFace){
        .rect = faces.left, .ox = w / 2, .oy = h / 2, .oz = d / 2,
        .uz = -1, .vy = -1, .nx = 1,
    };
    definitions[4] = (WitchLayerFace){
        .rect = faces.top, .ox = -w / 2, .oy = h / 2, .oz = -d / 2,
        .ux = 1, .vz = 1, .ny = 1,
    };
    definitions[5] = (WitchLayerFace){
        .rect = faces.bottom, .ox = -w / 2, .oy = -h / 2, .oz = d / 2,
        .ux = 1, .vz = -1, .ny = -1,
    };
}

static SCNGeometry *WitchLayerBoxGeometry(CGFloat partWidth, CGFloat partHeight, CGFloat partDepth,
                                          WitchFaceSet faces, UIImage *texture,
                                          CGFloat textureWidth, CGFloat textureHeight,
                                          BOOL alphaCutout) {
    if (!texture || textureWidth <= 0 || textureHeight <= 0) return nil;
    WitchLayerFace definitions[6];
    WitchMakeLayerFaces(partWidth, partHeight, partDepth, faces, definitions);

    WitchMeshBuilder mesh;
    memset(&mesh, 0, sizeof(mesh));

    for (int f = 0; f < 6; f++) {
        WitchLayerFace face = definitions[f];
        CGFloat columns = CGRectGetWidth(face.rect);
        CGFloat rows = CGRectGetHeight(face.rect);
        if (columns <= 0 || rows <= 0) continue;

        WitchVec3 origin = WitchV3(face.ox, face.oy, face.oz);
        WitchVec3 u = WitchV3(face.ux, face.uy, face.uz);
        WitchVec3 v = WitchV3(face.vx, face.vy, face.vz);
        WitchVec3 n = WitchV3(face.nx, face.ny, face.nz);
        WitchVec3 a = origin;
        WitchVec3 b = WitchVAdd(origin, WitchVScale(u, (float)columns));
        WitchVec3 c = WitchVAdd(b, WitchVScale(v, (float)rows));
        WitchVec3 d = WitchVAdd(origin, WitchVScale(v, (float)rows));

        const float insetU = 0.01f / (float)textureWidth;
        const float insetV = 0.01f / (float)textureHeight;
        float u0 = ((float)CGRectGetMinX(face.rect) / (float)textureWidth) + insetU;
        float u1 = ((float)CGRectGetMaxX(face.rect) / (float)textureWidth) - insetU;
        float v0 = ((float)CGRectGetMinY(face.rect) / (float)textureHeight) + insetV;
        float v1 = ((float)CGRectGetMaxY(face.rect) / (float)textureHeight) - insetV;

        WitchMeshAddQuad(&mesh, a, d, c, b, n,
                         u0, v0, u0, v1, u1, v1, u1, v0);
    }

    SCNGeometry *geometry = WitchMeshCreateGeometry(&mesh, texture, alphaCutout);
    WitchMeshFree(&mesh);
    return geometry;
}

#pragma mark - View

@interface Skin3DView () <UIGestureRecognizerDelegate>
@property (nonatomic, strong) SCNView *scnView;
@property (nonatomic, strong) SCNScene *scene;
@property (nonatomic, strong) SCNNode *spinNode;
@property (nonatomic, strong) SCNNode *characterNode;
@property (nonatomic, strong) SCNNode *animationRoot;
@property (nonatomic, strong) SCNNode *cameraNode;
@property (nonatomic, strong) SCNNode *cameraTarget;
@property (nonatomic, strong) SCNNode *headPivot;
@property (nonatomic, strong) SCNNode *leftArmPivot;
@property (nonatomic, strong) SCNNode *rightArmPivot;
@property (nonatomic, strong) SCNNode *leftLegPivot;
@property (nonatomic, strong) SCNNode *rightLegPivot;
@property (nonatomic, strong) SCNNode *capeNode;
@property (nonatomic, strong) SCNNode *capeTiltNode;
@property (nonatomic, strong) UIImage *skinImage;
@property (nonatomic, strong) UIImage *capeImage;
@property (nonatomic, assign) Skin3DModel requestedModel;
@property (nonatomic, assign) Skin3DModel resolvedModel;
@property (nonatomic, assign) CGFloat panStartYaw;
@property (nonatomic, assign) CGFloat panStartPitch;
@property (nonatomic, assign) CGFloat pinchStartDistance;
@property (nonatomic, strong) CADisplayLink *displayLink;
@property (nonatomic, assign) CFTimeInterval lastTickTime;
@property (nonatomic, assign) CGFloat animationTime;
@end

static const CGFloat kCameraBaseY   = 21.0;
static const CGFloat kCameraBaseZ   = 91.0;
static const CGFloat kCameraTargetY = 16.0;
static const CGFloat kModelCenterY  = 16.0;

@implementation Skin3DView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;

    _requestedModel = Skin3DModelAuto;
    _resolvedModel = Skin3DModelClassic;
    _animation = Skin3DAnimationIdle;
    _autoRotate = NO;
    _previewSize = 96.0;

    self.backgroundColor = UIColor.clearColor;
    self.opaque = NO;
    self.clipsToBounds = YES;

    _scnView = [[SCNView alloc] init];
    _scnView.translatesAutoresizingMaskIntoConstraints = NO;
    _scnView.backgroundColor = UIColor.clearColor;
    _scnView.opaque = NO;
    _scnView.layer.opaque = NO;
    _scnView.antialiasingMode = SCNAntialiasingModeMultisampling4X;
    _scnView.preferredFramesPerSecond = 60;
    _scnView.rendersContinuously = NO;
    _scnView.allowsCameraControl = NO;
    [self addSubview:_scnView];
    [NSLayoutConstraint activateConstraints:@[
        [_scnView.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
        [_scnView.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
        [_scnView.topAnchor constraintEqualToAnchor:self.topAnchor],
        [_scnView.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
    ]];

    [self buildScene];
    [self installGestures];
    [self applyPreviewSize];
    return self;
}

- (void)setPreviewSize:(CGFloat)previewSize {
    _previewSize = MAX(32.0, previewSize);
    [self applyPreviewSize];
}

- (void)applyPreviewSize {
    if (!_cameraNode) return;
    CGFloat base = hypot(kCameraBaseZ, kCameraBaseY - kCameraTargetY);
    CGFloat distance = base * (96.0 / MAX(_previewSize, 32.0));
    [self setCameraDistance:distance];
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (self.window) {
        // The display link drives the node transforms; SceneKit needs to keep
        // drawing while those transforms change.
        _scnView.rendersContinuously = YES;
        [self startDisplayLinkIfNeeded];
    } else {
        _scnView.rendersContinuously = NO;
        [_displayLink invalidate];
        _displayLink = nil;
    }
}

- (void)dealloc {
    [_displayLink invalidate];
}

#pragma mark - Scene construction

- (void)buildScene {
    SCNScene *scene = [[SCNScene alloc] init];
    scene.background.contents = UIColor.clearColor;
    _scene = scene;
    _scnView.scene = scene;

    // Lights
    SCNNode *ambient = [SCNNode node];
    ambient.light = [SCNLight light];
    ambient.light.type = SCNLightTypeAmbient;
    ambient.light.color = [UIColor colorWithWhite:1.0 alpha:1.0];
    ambient.light.intensity = 420;
    [scene.rootNode addChildNode:ambient];

    SCNNode *key = [SCNNode node];
    key.light = [SCNLight light];
    key.light.type = SCNLightTypeDirectional;
    key.light.color = UIColor.whiteColor;
    key.light.intensity = 820;
    key.position = SCNVector3Make(24, 42, 32);
    [scene.rootNode addChildNode:key];

    SCNNode *fill = [SCNNode node];
    fill.light = [SCNLight light];
    fill.light.type = SCNLightTypeDirectional;
    fill.light.color = [UIColor colorWithRed:0.75 green:0.82 blue:1.0 alpha:1.0];
    fill.light.intensity = 320;
    fill.position = SCNVector3Make(-28, 10, -22);
    [scene.rootNode addChildNode:fill];

    // Camera rig: camera always looks at cameraTarget via constraint.
    _cameraTarget = [SCNNode node];
    _cameraTarget.position = SCNVector3Make(0, kCameraTargetY, 0);
    [scene.rootNode addChildNode:_cameraTarget];

    SCNNode *cameraNode = [SCNNode node];
    SCNCamera *camera = [SCNCamera camera];
    camera.fieldOfView = 24.0;
    camera.zNear = 1.0;
    camera.zFar = 500.0;
    cameraNode.camera = camera;
    cameraNode.position = SCNVector3Make(0, kCameraBaseY, kCameraBaseZ);
    cameraNode.constraints = @[[SCNLookAtConstraint lookAtConstraintWithTarget:_cameraTarget]];
    [scene.rootNode addChildNode:cameraNode];
    _cameraNode = cameraNode;
    _scnView.pointOfView = cameraNode;

    // Character hierarchy: spinNode (auto-rotate) > characterNode (user pan,
    // positioned at the model centre so pitch/yaw orbit the body, not the
    // feet) > animationRoot (idle/walk/run transforms in ground coordinates).
    _spinNode = [SCNNode node];
    [scene.rootNode addChildNode:_spinNode];
    _characterNode = [SCNNode node];
    _characterNode.position = SCNVector3Make(0, kModelCenterY, 0);
    [_spinNode addChildNode:_characterNode];
    _animationRoot = [SCNNode node];
    _animationRoot.position = SCNVector3Make(0, -kModelCenterY, 0);
    [_characterNode addChildNode:_animationRoot];
}

- (void)setAutoRotate:(BOOL)autoRotate {
    _autoRotate = autoRotate;
}

- (void)setAnimation:(Skin3DAnimation)animation {
    _animation = animation;
    _animationTime = 0;
    if (animation == Skin3DAnimationNone) {
        [self resetJoints];
    }
}

#pragma mark - Display link & animations

- (void)startDisplayLinkIfNeeded {
    if (_displayLink || !self.window) return;
    _displayLink = [CADisplayLink displayLinkWithTarget:self selector:@selector(displayTick:)];
    _displayLink.preferredFramesPerSecond = 60;
    [_displayLink addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    _lastTickTime = 0;
}

- (void)displayTick:(CADisplayLink *)link {
    CFTimeInterval now = link.timestamp;
    if (_lastTickTime <= 0) _lastTickTime = now;
    CGFloat dt = (CGFloat)(now - _lastTickTime);
    _lastTickTime = now;
    dt = MIN(MAX(dt, 0.0), 0.05);

    if (_autoRotate && _spinNode) {
        SCNVector3 euler = _spinNode.eulerAngles;
        euler.y += dt * (2.0 * M_PI / 18.0);
        _spinNode.eulerAngles = euler;
    }

    if (_animation != Skin3DAnimationNone && _animationRoot) {
        _animationTime += dt;
        [self applyAnimationAtTime:_animationTime];
    }
}

- (void)resetJoints {
    if (_headPivot) _headPivot.eulerAngles = SCNVector3Zero;
    if (_leftArmPivot) _leftArmPivot.eulerAngles = SCNVector3Zero;
    if (_rightArmPivot) _rightArmPivot.eulerAngles = SCNVector3Zero;
    if (_leftLegPivot) _leftLegPivot.eulerAngles = SCNVector3Zero;
    if (_rightLegPivot) _rightLegPivot.eulerAngles = SCNVector3Zero;
    if (_animationRoot) {
        _animationRoot.position = SCNVector3Make(0, -kModelCenterY, 0);
        _animationRoot.eulerAngles = SCNVector3Zero;
    }
    if (_capeTiltNode) _capeTiltNode.eulerAngles = SCNVector3Make(kCapeDefaultAngle, 0, 0);
}

- (void)applyAnimationAtTime:(CGFloat)time {
    [self resetJoints];
    CGFloat basicArmRotationZ = M_PI * 0.02;
    CGFloat basicCapeRotationX = M_PI * 0.06;

    switch (_animation) {
        case Skin3DAnimationIdle: {
            CGFloat t = time * 2.0;
            _leftArmPivot.eulerAngles = SCNVector3Make(0, 0, cos(t) * 0.03 + basicArmRotationZ);
            _rightArmPivot.eulerAngles = SCNVector3Make(0, 0, cos(t + M_PI) * 0.03 - basicArmRotationZ);
            if (_capeTiltNode) {
                _capeTiltNode.eulerAngles = SCNVector3Make(sin(t) * 0.01 + basicCapeRotationX, 0, 0);
            }
            break;
        }
        case Skin3DAnimationWalk: {
            CGFloat t = time * 8.0;
            _leftLegPivot.eulerAngles = SCNVector3Make(sin(t) * 0.5, 0, 0);
            _rightLegPivot.eulerAngles = SCNVector3Make(sin(t + M_PI) * 0.5, 0, 0);
            _leftArmPivot.eulerAngles = SCNVector3Make(sin(t + M_PI) * 0.5, 0,
                                                       cos(t) * 0.03 + basicArmRotationZ);
            _rightArmPivot.eulerAngles = SCNVector3Make(sin(t) * 0.5, 0,
                                                        cos(t + M_PI) * 0.03 - basicArmRotationZ);
            _headPivot.eulerAngles = SCNVector3Make(sin(t / 5.0) * 0.1, sin(t / 4.0) * 0.2, 0);
            if (_capeTiltNode) {
                _capeTiltNode.eulerAngles = SCNVector3Make(sin(t / 1.5) * 0.06 + basicCapeRotationX, 0, 0);
            }
            break;
        }
        case Skin3DAnimationRun: {
            CGFloat t = time * 15.0 + M_PI * 0.5;
            _leftLegPivot.eulerAngles = SCNVector3Make(cos(t + M_PI) * 1.3, 0, 0);
            _rightLegPivot.eulerAngles = SCNVector3Make(cos(t) * 1.3, 0, 0);
            _leftArmPivot.eulerAngles = SCNVector3Make(cos(t) * 1.5, 0,
                                                       cos(t) * 0.1 + M_PI * 0.1);
            _rightArmPivot.eulerAngles = SCNVector3Make(cos(t + M_PI) * 1.5, 0,
                                                        cos(t + M_PI) * 0.1 - M_PI * 0.1);
            _animationRoot.position = SCNVector3Make(cos(t) * 0.15, -kModelCenterY + cos(t * 2.0) * 0.6, 0);
            _animationRoot.eulerAngles = SCNVector3Make(0, 0, cos(t + M_PI) * 0.01);
            if (_capeTiltNode) {
                _capeTiltNode.eulerAngles = SCNVector3Make(sin(t * 2.0) * 0.1 + M_PI * 0.3, 0, 0);
            }
            break;
        }
        case Skin3DAnimationNone:
            break;
    }
}

#pragma mark - Skin building

- (void)attachLayerGeometry:(SCNGeometry *)geometry to:(SCNNode *)parent position:(SCNVector3)position {
    if (!geometry || !parent) return;
    SCNNode *node = [SCNNode nodeWithGeometry:geometry];
    node.position = position;
    [parent addChildNode:node];
}

- (void)setSkinImage:(UIImage *)image model:(Skin3DModel)model {
    _requestedModel = model;
    _skinImage = image;
    [self rebuildCharacter];
}

- (void)setCapeImage:(UIImage *)image {
    _capeImage = image;
    [self rebuildCape];
}

- (void)rebuildCharacter {
    [_characterNode removeFromParentNode];
    _characterNode = [SCNNode node];
    _characterNode.position = SCNVector3Make(0, kModelCenterY, 0);
    [_spinNode addChildNode:_characterNode];
    _animationRoot = [SCNNode node];
    _animationRoot.position = SCNVector3Make(0, -kModelCenterY, 0);
    [_characterNode addChildNode:_animationRoot];
    _headPivot = nil;
    _leftArmPivot = nil;
    _rightArmPivot = nil;
    _leftLegPivot = nil;
    _rightLegPivot = nil;
    _capeNode = nil;
    _capeTiltNode = nil;
    _resolvedModel = Skin3DModelClassic;

    if (!_skinImage) {
        [self resetJoints];
        return;
    }

    WitchSkinInfo info = {0};
    UIImage *skin = WitchNormalizeSkin(_skinImage, &info);
    if (!skin) return;

    BOOL slim = (_requestedModel == Skin3DModelAuto) ? info.slim
                                                     : (_requestedModel == Skin3DModelSlim);
    _resolvedModel = slim ? Skin3DModelSlim : Skin3DModelClassic;
    CGFloat armW = slim ? 3.0 : 4.0;
    CGFloat armX = 4.0 + armW / 2.0;
    WitchFaceSet rightArmFaces = WitchArmFaces(NO, NO, slim);
    WitchFaceSet leftArmFaces = WitchArmFaces(YES, NO, slim);

    // Head (pivot at the neck so head-bobbing animations rotate naturally).
    _headPivot = [SCNNode node];
    _headPivot.position = SCNVector3Make(0, 24, 0);
    [_animationRoot addChildNode:_headPivot];
    [self attachLayerGeometry:WitchLayerBoxGeometry(8, 8, 8, kHeadFaces, skin, 64, 64, NO)
                           to:_headPivot
                     position:SCNVector3Make(0, 4, 0)];

    // Torso.
    [self attachLayerGeometry:WitchLayerBoxGeometry(8, 12, 4, kBodyFaces, skin, 64, 64, NO)
                           to:_animationRoot
                     position:SCNVector3Make(0, 18, 0)];

    // Arms (pivot at the shoulder).
    _rightArmPivot = [SCNNode node];
    _rightArmPivot.position = SCNVector3Make(-armX, 24, 0);
    [_animationRoot addChildNode:_rightArmPivot];
    [self attachLayerGeometry:WitchLayerBoxGeometry(armW, 12, 4, rightArmFaces, skin, 64, 64, NO)
                           to:_rightArmPivot
                     position:SCNVector3Make(0, -6, 0)];

    _leftArmPivot = [SCNNode node];
    _leftArmPivot.position = SCNVector3Make(armX, 24, 0);
    [_animationRoot addChildNode:_leftArmPivot];
    [self attachLayerGeometry:WitchLayerBoxGeometry(armW, 12, 4, leftArmFaces, skin, 64, 64, NO)
                           to:_leftArmPivot
                     position:SCNVector3Make(0, -6, 0)];

    // Legs (pivot at the hip).
    _rightLegPivot = [SCNNode node];
    _rightLegPivot.position = SCNVector3Make(-2, 12, 0);
    [_animationRoot addChildNode:_rightLegPivot];
    [self attachLayerGeometry:WitchLayerBoxGeometry(4, 12, 4, kRLegFaces, skin, 64, 64, NO)
                           to:_rightLegPivot
                     position:SCNVector3Make(0, -6, 0)];

    _leftLegPivot = [SCNNode node];
    _leftLegPivot.position = SCNVector3Make(2, 12, 0);
    [_animationRoot addChildNode:_leftLegPivot];
    [self attachLayerGeometry:WitchLayerBoxGeometry(4, 12, 4, kLLegFaces, skin, 64, 64, NO)
                           to:_leftLegPivot
                     position:SCNVector3Make(0, -6, 0)];

    // Outer (overlay) layer: inflated copies of the part boxes (vanilla uses
    // +0.5 px per side for the hat and +0.25 px per side for everything
    // else), with alpha cutout. Fully opaque skins are old-format skins with
    // no usable overlay; rendering it would show a solid shell, so skip it
    // exactly like skinview-utils does.
    if (!info.opaque) {
        const CGFloat headInflate = 0.5;
        const CGFloat limbInflate = 0.25;
        [self attachLayerGeometry:WitchLayerBoxGeometry(8 + headInflate * 2, 8 + headInflate * 2, 8 + headInflate * 2,
                                                        kHeadFacesO, skin, 64, 64, YES)
                               to:_headPivot
                         position:SCNVector3Make(0, 4, 0)];
        [self attachLayerGeometry:WitchLayerBoxGeometry(8 + limbInflate * 2, 12 + limbInflate * 2, 4 + limbInflate * 2,
                                                        kBodyFacesO, skin, 64, 64, YES)
                               to:_animationRoot
                         position:SCNVector3Make(0, 18, 0)];
        [self attachLayerGeometry:WitchLayerBoxGeometry(armW + limbInflate * 2, 12 + limbInflate * 2, 4 + limbInflate * 2,
                                                        WitchArmFaces(NO, YES, slim), skin, 64, 64, YES)
                               to:_rightArmPivot
                         position:SCNVector3Make(0, -6, 0)];
        [self attachLayerGeometry:WitchLayerBoxGeometry(armW + limbInflate * 2, 12 + limbInflate * 2, 4 + limbInflate * 2,
                                                        WitchArmFaces(YES, YES, slim), skin, 64, 64, YES)
                               to:_leftArmPivot
                         position:SCNVector3Make(0, -6, 0)];
        [self attachLayerGeometry:WitchLayerBoxGeometry(4 + limbInflate * 2, 12 + limbInflate * 2, 4 + limbInflate * 2,
                                                        kRLegFacesO, skin, 64, 64, YES)
                               to:_rightLegPivot
                         position:SCNVector3Make(0, -6, 0)];
        [self attachLayerGeometry:WitchLayerBoxGeometry(4 + limbInflate * 2, 12 + limbInflate * 2, 4 + limbInflate * 2,
                                                        kLLegFacesO, skin, 64, 64, YES)
                               to:_leftLegPivot
                         position:SCNVector3Make(0, -6, 0)];
    }

    [self rebuildCape];
    [self resetJoints];

    // Pop-in animation.
    _characterNode.opacity = 0.0;
    _characterNode.scale = SCNVector3Make(0.92, 0.92, 0.92);
    [SCNTransaction begin];
    [SCNTransaction setAnimationDuration:0.28];
    [SCNTransaction setAnimationTimingFunction:[CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut]];
    _characterNode.opacity = 1.0;
    _characterNode.scale = SCNVector3Make(1, 1, 1);
    [SCNTransaction commit];
}

- (void)rebuildCape {
    [_capeNode removeFromParentNode];
    _capeNode = nil;
    _capeTiltNode = nil;
    if (!_capeImage || !_animationRoot) return;

    UIImage *cape = WitchNormalizeCape(_capeImage);
    if (!cape) return;

    // Cape atlas layout (64x32, or the 22x17 / 46x22 legacy subsets). The
    // outside of the cape is the (1,1) region and is mapped to the box's
    // back face; the cape hangs behind the body facing away from it, so the
    // back face is what viewers see from behind.
    WitchFaceSet faces = {
        .front  = {12, 1, 10, 16},
        .right  = {11, 1, 1, 16},
        .back   = {1, 1, 10, 16},
        .left   = {0, 1, 1, 16},
        .top    = {1, 0, 10, 1},
        .bottom = {11, 0, 10, 1},
    };
    CGImageRef capeCG = cape.CGImage;
    CGFloat textureW = 64, textureH = 32;
    if (capeCG) {
        size_t width = CGImageGetWidth(capeCG);
        size_t height = CGImageGetHeight(capeCG);
        if ((CGFloat)width * 17 == (CGFloat)height * 22) {
            textureW = 22;
            textureH = 17;
        } else if ((CGFloat)width * 11 == (CGFloat)height * 23) {
            textureW = 46;
            textureH = 22;
        }
    }
    SCNGeometry *geometry = WitchLayerBoxGeometry(10, 16, 1, faces, cape, textureW, textureH, YES);
    if (!geometry) return;
    SCNNode *mesh = [SCNNode nodeWithGeometry:geometry];
    // Clear of the inflated jacket back (z = -2.25) so the cape never sinks
    // into the torso overlay.
    mesh.position = SCNVector3Make(0, -8, -1.0);

    _capeTiltNode = [SCNNode node];
    _capeTiltNode.eulerAngles = SCNVector3Make(kCapeDefaultAngle, 0, 0);
    [_capeTiltNode addChildNode:mesh];

    _capeNode = [SCNNode node];
    _capeNode.position = SCNVector3Make(0, 24, -2);
    [_capeNode addChildNode:_capeTiltNode];
    [_animationRoot addChildNode:_capeNode];
}

#pragma mark - Gestures

- (void)installGestures {
    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePan:)];
    pan.delegate = self;
    pan.maximumNumberOfTouches = 1;
    [self addGestureRecognizer:pan];

    UIPinchGestureRecognizer *pinch = [[UIPinchGestureRecognizer alloc] initWithTarget:self action:@selector(handlePinch:)];
    [self addGestureRecognizer:pinch];

    UITapGestureRecognizer *doubleTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleDoubleTap:)];
    doubleTap.numberOfTapsRequired = 2;
    [self addGestureRecognizer:doubleTap];
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gestureRecognizer {
    if ([gestureRecognizer isKindOfClass:[UIPanGestureRecognizer class]]) {
        CGPoint v = [(UIPanGestureRecognizer *)gestureRecognizer velocityInView:self];
        return fabs(v.x) > fabs(v.y);
    }
    return YES;
}

- (void)handlePan:(UIPanGestureRecognizer *)pan {
    if (pan.state == UIGestureRecognizerStateBegan) {
        _panStartYaw = _characterNode.eulerAngles.y;
        _panStartPitch = _characterNode.eulerAngles.x;
    } else if (pan.state == UIGestureRecognizerStateChanged) {
        CGPoint t = [pan translationInView:self];
        SCNVector3 euler = _characterNode.eulerAngles;
        euler.y = _panStartYaw + t.x * 0.011;
        CGFloat pitch = _panStartPitch + t.y * 0.004;
        pitch = MAX(-0.38, MIN(0.38, pitch));
        euler.x = pitch;
        _characterNode.eulerAngles = euler;
    }
}

- (void)handlePinch:(UIPinchGestureRecognizer *)pinch {
    if (pinch.state == UIGestureRecognizerStateBegan) {
        _pinchStartDistance = [self cameraDistance];
    } else if (pinch.state == UIGestureRecognizerStateChanged) {
        CGFloat dist = _pinchStartDistance / MAX(pinch.scale, 0.05);
        [self setCameraDistance:dist];
    }
}

- (void)handleDoubleTap:(UITapGestureRecognizer *)tap {
    [SCNTransaction begin];
    [SCNTransaction setAnimationDuration:0.35];
    [SCNTransaction setAnimationTimingFunction:[CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut]];
    _characterNode.eulerAngles = SCNVector3Make(0, 0, 0);
    [self applyPreviewSize];
    [SCNTransaction commit];
}

- (CGFloat)cameraDistance {
    SCNVector3 p = _cameraNode.position;
    SCNVector3 t = _cameraTarget.position;
    return hypot(p.x - t.x, hypot(p.y - t.y, p.z - t.z));
}

- (void)setCameraDistance:(CGFloat)distance {
    CGFloat clamped = MAX(52.0, MIN(140.0, distance));
    // Keep the base viewing direction (0, dy, dz) normalized from the rig.
    CGFloat dy = kCameraBaseY - kCameraTargetY;
    CGFloat dz = kCameraBaseZ;
    CGFloat len = hypot(dy, dz);
    CGFloat ny = dy / len, nz = dz / len;
    _cameraNode.position = SCNVector3Make(0, kCameraTargetY + ny * clamped, nz * clamped);
}

@end

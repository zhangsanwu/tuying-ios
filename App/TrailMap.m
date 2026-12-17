#import "TrailMap.h"
#if !TARGET_OS_SIMULATOR
#import <AMapFoundationKit/AMapFoundationKit.h>
#import <MAMapKit/MAMapKit.h>

void TYStartMap(NSString *key) {
    [MAMapView updatePrivacyShow:AMapPrivacyShowStatusDidShow privacyInfo:AMapPrivacyInfoStatusDidContain];
    [MAMapView updatePrivacyAgree:AMapPrivacyAgreeStatusDidAgree];
    [AMapServices sharedServices].enableHTTPS = YES;
    [AMapServices sharedServices].apiKey = key;
}

void TYStopMap(void) {
    [MAMapView updatePrivacyAgree:AMapPrivacyAgreeStatusNotAgree];
}

// Convert Core Location coordinates exactly once, only at the display boundary.
static CLLocationCoordinate2D projected(CLLocation *fix) {
    CLLocationCoordinate2D raw = fix.coordinate;
    if (!AMapDataAvailableForCoordinate(raw)) return raw;
    CLLocationCoordinate2D result = AMapCoordinateConvert(raw, AMapCoordinateTypeGPS);
    return CLLocationCoordinate2DIsValid(result) ? result : raw;
}

static UIColor *lime(void) {
    return [UIColor colorWithRed:0.83 green:1 blue:0.32 alpha:1];
}

static MAPointAnnotation *pin(CLLocation *fix, NSString *title) {
    MAPointAnnotation *p = [MAPointAnnotation new];
    p.title = title;
    p.coordinate = projected(fix);
    return p;
}

@interface TYTrailMap () <MAMapViewDelegate>
@end

@implementation TYTrailMap {
    MAMapView *_map;
    UILabel *_notice;
    NSMutableArray<MAPolyline *> *_lines;
    NSMutableArray<MAPointAnnotation *> *_pins;
    MAPointAnnotation *_cursor;
    BOOL _follow, _fitted, _live;
    NSInteger _reset;
    CLLocation *_focus;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        _follow = YES;
        _lines = [NSMutableArray array];
        _pins = [NSMutableArray array];
        _map = [[MAMapView alloc] initWithFrame:self.bounds];
        _map.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        _map.delegate = self;
        _map.mapType = MAMapTypeStandardNight;
        _map.showsUserLocation = NO;
        _map.rotateEnabled = NO;
        _map.rotateCameraEnabled = NO;
        _map.showsCompass = NO;
        _map.showsScale = NO;
        [self addSubview:_map];
        _notice = [UILabel new];
        _notice.text = @"高德加载失败，请检查网络及 iOS Key";
        _notice.font = [UIFont systemFontOfSize:12];
        _notice.textAlignment = NSTextAlignmentCenter;
        _notice.textColor = UIColor.whiteColor;
        _notice.backgroundColor = [UIColor.blackColor colorWithAlphaComponent:0.75];
        _notice.hidden = YES;
        [self addSubview:_notice];
    }
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    _map.frame = self.bounds;
    _notice.frame = CGRectMake(8, MAX(0, CGRectGetHeight(self.bounds) - 62), MAX(0, CGRectGetWidth(self.bounds) - 16), 26);
    [self fitIfNeeded];
}

- (void)fitIfNeeded {
    if (_fitted || CGRectGetWidth(self.bounds) < 80 || CGRectGetHeight(self.bounds) < 80) return;
    if (_live && _focus) {
        _fitted = YES;
        [_map setZoomLevel:16 animated:NO];
        [_map setCenterCoordinate:_cursor.coordinate animated:NO];
    } else if (!_live && _pins.count) {
        _fitted = YES;
        if (_lines.count) {
            [_map showOverlays:_lines edgePadding:(_map.scrollEnabled ? UIEdgeInsetsMake(78,28,34,28) : UIEdgeInsetsMake(20,28,22,28)) animated:NO];
        } else {
            [_map showAnnotations:_pins edgePadding:UIEdgeInsetsMake(24,28,28,28) animated:NO];
        }
    }
}

- (void)displayPaths:(NSArray<NSArray<CLLocation *> *> *)paths
               marks:(NSArray<CLLocation *> *)marks
               focus:(CLLocation *)focus
               reset:(NSInteger)reset
         interactive:(BOOL)interactive
           completed:(BOOL)completed {
    _live = !completed;
    _map.scrollEnabled = interactive;
    _map.zoomEnabled = interactive;
    if (_lines.count) [_map removeOverlays:_lines];
    [_lines removeAllObjects];
    for (NSArray<CLLocation *> *segment in paths) {
        if (segment.count < 2) continue;
        NSMutableData *data = [NSMutableData dataWithLength:segment.count * sizeof(CLLocationCoordinate2D)];
        CLLocationCoordinate2D *points = data.mutableBytes;
        for (NSUInteger i = 0; i < segment.count; i++) points[i] = projected(segment[i]);
        MAPolyline *line = [MAPolyline polylineWithCoordinates:points count:segment.count];
        if (line) [_lines addObject:line];
    }
    if (_lines.count) [_map addOverlays:_lines];

    if (_pins.count) [_map removeAnnotations:_pins];
    [_pins removeAllObjects];
    CLLocation *first = paths.firstObject.firstObject;
    CLLocation *last = paths.lastObject.lastObject;
    if (first) [_pins addObject:pin(first, @"起点")];
    if (completed && last) [_pins addObject:pin(last, @"终点")];
    NSInteger index = 0;
    for (CLLocation *mark in marks) {
        MAPointAnnotation *flag = pin(mark, @"标记");
        flag.subtitle = [NSString stringWithFormat:@"%ld", (long)++index];
        [_pins addObject:flag];
    }
    if (_pins.count) [_map addAnnotations:_pins];

    [self moveCursor:focus reset:reset];
}

- (void)moveCursor:(CLLocation *)focus reset:(NSInteger)reset {
    if (!_live && focus && (_reset != reset || !_focus)) {
        _fitted = YES;
        [_map setZoomLevel:16 animated:NO];
        [_map setCenterCoordinate:projected(focus) animated:NO];
    } else if (!_live && !focus && _focus) {
        _fitted = NO;
    }
    if (_reset != reset) {
        _reset = reset;
        _follow = YES;
    }
    _focus = focus;
    if (_live && focus) {
        if (!_cursor) {
            _cursor = pin(focus, @"当前位置");
            [_map addAnnotation:_cursor];
        } else {
            _cursor.coordinate = projected(focus);
        }
        if (_follow && _fitted) [_map setCenterCoordinate:_cursor.coordinate animated:NO];
    } else if (_cursor) {
        [_map removeAnnotation:_cursor];
        _cursor = nil;
        _fitted = NO;
        _follow = YES;
    }
    [self fitIfNeeded];
}

- (void)mapView:(MAMapView *)mapView regionWillChangeAnimated:(BOOL)animated wasUserAction:(BOOL)manual {
    if (manual) _follow = NO;
}

- (MAOverlayRenderer *)mapView:(MAMapView *)mapView rendererForOverlay:(id<MAOverlay>)overlay {
    if (![overlay isKindOfClass:MAPolyline.class]) return nil;
    MAPolylineRenderer *renderer = [[MAPolylineRenderer alloc] initWithPolyline:(MAPolyline *)overlay];
    renderer.strokeColor = lime();
    renderer.lineWidth = 4;
    return renderer;
}

- (MAAnnotationView *)mapView:(MAMapView *)mapView viewForAnnotation:(id<MAAnnotation>)annotation {
    if (![annotation isKindOfClass:MAPointAnnotation.class]) return nil;
    NSString *title = ((MAPointAnnotation *)annotation).title;
    BOOL current = [title isEqualToString:@"当前位置"];
    BOOL marked = [title isEqualToString:@"标记"];
    BOOL orange = marked || [title isEqualToString:@"终点"];
    MAAnnotationView *view = [[MAAnnotationView alloc] initWithAnnotation:annotation reuseIdentifier:title];
    view.zIndex = current ? 10 : marked ? 5 : 1;
    view.canShowCallout = YES;
    if (marked) {
        NSString *number = ((MAPointAnnotation *)annotation).subtitle;
        UIGraphicsImageRenderer *flag = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(42,36)];
        view.image = [flag imageWithActions:^(UIGraphicsImageRendererContext *context) {
            [UIColor.systemYellowColor setFill];
            [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(3,1,36,20) cornerRadius:5] fill];
            [[UIBezierPath bezierPathWithRect:CGRectMake(4,14,2,17)] fill];
            [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(1,26,8,8)] fill];
            NSDictionary *attrs = @{NSFontAttributeName:[UIFont boldSystemFontOfSize:12], NSForegroundColorAttributeName:UIColor.blackColor};
            CGSize size = [number sizeWithAttributes:attrs];
            [number drawAtPoint:CGPointMake((42-size.width)/2, (22-size.height)/2) withAttributes:attrs];
        }];
        view.centerOffset = CGPointMake(16,-12);
    } else if (current) {
        UIImageSymbolConfiguration *size = [UIImageSymbolConfiguration configurationWithPointSize:21 weight:UIImageSymbolWeightBold];
        UIImage *symbol = [UIImage systemImageNamed:current ? @"location.fill" : @"flag.fill" withConfiguration:size];
        view.image = [symbol imageWithTintColor:orange ? UIColor.systemOrangeColor : lime() renderingMode:UIImageRenderingModeAlwaysOriginal];
        view.layer.shadowOpacity = 0.8;
        view.layer.shadowRadius = 3;
    } else {
        UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(16,16)];
        view.image = [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
            [UIColor.whiteColor setFill];
            [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(0,0,16,16)] fill];
            [(orange ? UIColor.systemOrangeColor : UIColor.blackColor) setFill];
            [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(2,2,12,12)] fill];
        }];
    }
    return view;
}

- (void)mapView:(MAMapView *)mapView didSelectAnnotationView:(MAAnnotationView *)view {
    if (![view.annotation isKindOfClass:MAPointAnnotation.class]) return;
    MAPointAnnotation *pin = (MAPointAnnotation *)view.annotation;
    if (self.onMark && [pin.title isEqualToString:@"标记"] && pin.subtitle.integerValue > 0) {
        self.onMark(pin.subtitle.integerValue - 1);
    }
}

- (void)mapViewDidFailLoadingMap:(MAMapView *)mapView withError:(NSError *)error {
    _notice.hidden = NO;
}

- (void)mapViewDidFinishLoadingMap:(MAMapView *)mapView {
    _notice.hidden = YES;
}

- (void)detach {
    _map.delegate = nil;
    [_map removeFromSuperview];
}
@end
#endif

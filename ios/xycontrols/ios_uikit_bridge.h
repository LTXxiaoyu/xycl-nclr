#pragma once
#import <UIKit/UIKit.h>

#define CLIPBOARD_COPY 2000
#define CLIPBOARD_PASTE 2001

extern UIViewController* tmpRootVC;

void showDialog(NSString* title, NSString* message);

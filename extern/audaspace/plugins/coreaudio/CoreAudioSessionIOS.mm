/* SPDX-FileCopyrightText: 2026 Blender Authors
 *
 * SPDX-License-Identifier: Apache-2.0 */

/* -=S=-: the iPadOS audio session for the CoreAudio device (see CoreAudioSessionIOS.h). */

#include "CoreAudioSessionIOS.h"

#import <AVFAudio/AVFAudio.h>
#import <UIKit/UIKit.h>

#include <atomic>
#include <cstdint>

bool AUD_coreaudio_ios_session_setup(double rate, int buffersize)
{
	@autoreleasepool
	{
		AVAudioSession* session = [AVAudioSession sharedInstance];
		NSError* error = nil;
		if(![session setCategory:AVAudioSessionCategoryPlayback mode:AVAudioSessionModeDefault options:0 error:&error])
		{
			NSLog(@"-=S=- audio: could not set the audio session's category: %@", error);
			return false;
		}
		/* Preferences only: the system may choose otherwise. The output unit converts from the
		 * device's stream format to the hardware's. */
		if(rate > 0)
			[session setPreferredSampleRate:rate error:nil];
		if(rate > 0 && buffersize > 0)
			[session setPreferredIOBufferDuration:double(buffersize) / rate error:nil];
		return true;
	}
}

/* The session's state is changed on one serial queue: activation waits for it (the unit starts
 * right after), deactivation runs on it later. A generation number calls off a deactivation that
 * an activation overtook. */
static dispatch_queue_t session_queue()
{
	static dispatch_queue_t queue = dispatch_queue_create("org.sharit.audio-session", DISPATCH_QUEUE_SERIAL);
	return queue;
}

static bool session_active = false;
/** The output unit holds the session (acquired and not yet released). */
static bool session_held = false;
static std::atomic<uint64_t> session_generation{0};
static std::atomic<int> session_activations{0};
static std::atomic<bool> app_in_background{false};

static void session_observe();

static void session_set_active(bool active)
{
	@autoreleasepool
	{
		NSError* error = nil;
		AVAudioSessionSetActiveOptions options = active ? 0 : AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation;
		if(![[AVAudioSession sharedInstance] setActive:active withOptions:options error:&error])
		{
			NSLog(@"-=S=- audio: could not %s the audio session: %@", active ? "activate" : "deactivate", error);
			if(active)
				return;
		}
		session_active = active;
		if(active)
			session_activations++;
	}
}

bool AUD_coreaudio_ios_session_acquire()
{
	session_observe();
	session_generation++;
	__block bool active = false;
	dispatch_sync(session_queue(), ^{
		session_held = true;
		if(!session_active)
			session_set_active(true);
		active = session_active;
	});
	return active;
}

void AUD_coreaudio_ios_session_release(double seconds)
{
	const uint64_t generation = ++session_generation;
	void (^release)(void) = ^{
		if(session_generation != generation)
			return;
		session_held = false;
		if(session_active)
			session_set_active(false);
	};
	/* (In the background no sound is to come: other apps get theirs back at once.) */
	if(app_in_background)
		seconds = 0.0;
	if(seconds <= 0.0)
		dispatch_sync(session_queue(), release);
	else
		dispatch_after(dispatch_time(DISPATCH_TIME_NOW, int64_t(seconds * NSEC_PER_SEC)), session_queue(), release);
}

int AUD_coreaudio_ios_session_activations()
{
	return session_activations;
}

/* What the system does to the session behind the device's back: an interruption (a call, Siri,
 * another app's audio) and a reset of the audio services deactivate it, so the next sound has to
 * activate it again; when -=S=- leaves the screen nothing more is to play, so a session waiting
 * for its grace to end is released now (other apps' audio comes back). The timeline's playback
 * is stopped by Blender's side (`GHOST_SystemIOS.mm`, `wm_ios_native_ui.cc`). */
static void session_observe()
{
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		NSNotificationCenter* center = [NSNotificationCenter defaultCenter];
		AVAudioSession* session = [AVAudioSession sharedInstance];
		void (^deactivated)(void) = ^{
			dispatch_async(session_queue(), ^{
				session_active = false;
			});
		};
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
		[center addObserverForName:AVAudioSessionInterruptionNotification object:session queue:nil usingBlock:^(NSNotification* note) {
			if([note.userInfo[AVAudioSessionInterruptionTypeKey] unsignedIntegerValue] == AVAudioSessionInterruptionTypeBegan)
				deactivated();
		}];
#pragma clang diagnostic pop
		[center addObserverForName:AVAudioSessionMediaServicesWereResetNotification object:session queue:nil usingBlock:^(NSNotification*) {
			deactivated();
		}];
		[center addObserverForName:UIApplicationDidEnterBackgroundNotification object:nil queue:nil usingBlock:^(NSNotification*) {
			app_in_background = true;
			const uint64_t generation = ++session_generation;
			dispatch_async(session_queue(), ^{
				if(session_generation == generation && !session_held && session_active)
					session_set_active(false);
			});
		}];
		[center addObserverForName:UIApplicationWillEnterForegroundNotification object:nil queue:nil usingBlock:^(NSNotification*) {
			app_in_background = false;
		}];
	});
}

bool AUD_coreaudio_ios_session_is_active()
{
	__block bool active = false;
	dispatch_sync(session_queue(), ^{
		active = session_active;
	});
	return active;
}

#ifndef WITH_SHARIT_IPAD
void AUD_coreaudio_ios_bench_post(int what, int value)
{
	@autoreleasepool
	{
		AVAudioSession* session = [AVAudioSession sharedInstance];
		NSNotificationCenter* center = [NSNotificationCenter defaultCenter];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
		switch(what)
		{
		case 1:
			[center postNotificationName:AVAudioSessionInterruptionNotification object:session
								userInfo:@{AVAudioSessionInterruptionTypeKey: @(AVAudioSessionInterruptionTypeBegan)}];
			break;
		case 2:
			[center postNotificationName:AVAudioSessionInterruptionNotification object:session
								userInfo:@{AVAudioSessionInterruptionTypeKey: @(AVAudioSessionInterruptionTypeEnded),
										   AVAudioSessionInterruptionOptionKey: @(value ? AVAudioSessionInterruptionOptionShouldResume : 0)}];
			break;
		case 3:
			[center postNotificationName:AVAudioSessionRouteChangeNotification object:session
								userInfo:@{AVAudioSessionRouteChangeReasonKey: @(value)}];
			break;
		case 4:
			[center postNotificationName:AVAudioSessionMediaServicesWereResetNotification object:session userInfo:nil];
			break;
		case 5:
			[center postNotificationName:UIApplicationDidEnterBackgroundNotification object:nil userInfo:nil];
			break;
		case 6:
			[center postNotificationName:UIApplicationWillEnterForegroundNotification object:nil userInfo:nil];
			break;
		default:
			break;
		}
#pragma clang diagnostic pop
	}
}
#endif

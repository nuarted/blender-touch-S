/*******************************************************************************
 * Copyright 2009-2021 Jörg Müller
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *   http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 ******************************************************************************/

#pragma once

#ifdef COREAUDIO_PLUGIN
#define AUD_BUILD_PLUGIN
#endif

/**
 * @file CoreAudioDevice.h
 * @ingroup plugin
 * The CoreAudioDevice class.
 */

#include <atomic>
#include <memory>

#include <TargetConditionals.h>

#include <AudioToolbox/AudioToolbox.h>
#if TARGET_OS_IPHONE
/* -=S=-: iPadOS has no CoreAudioClock.h; the synchronizer counts the output unit's samples. */
#define AUD_COREAUDIO_IOS 1
/* Seconds the audio session stays active after the sound stopped. */
#define AUD_COREAUDIO_IOS_SESSION_GRACE 3.0
#else
#include <AudioToolbox/CoreAudioClock.h>
#endif
#include <AudioUnit/AudioUnit.h>

#include "devices/MixingThreadDevice.h"

AUD_NAMESPACE_BEGIN

/**
 * This device plays back through CoreAudio, the Apple audio API.
 */
class AUD_PLUGIN_API CoreAudioDevice : public MixingThreadDevice
{
private:
	uint32_t m_buffersize;

	/**
	 * Whether there is currently playback.
	 */
	bool m_playback;

	/**
	 * The CoreAudio AudioUnit.
	 */
	AudioUnit m_audio_unit;
	bool m_active{false};

#ifdef AUD_COREAUDIO_IOS
	/*
	 * The synchronizer's clock on iPadOS (CoreAudioClock.h does not exist there): the samples the
	 * output unit has played since the synchronizer started, counted in the render callback and
	 * carried on by the host clock between callbacks (or while the unit is stopped).
	 *
	 * The render callback is the only writer of the m_cb_* values, behind the sequence counter
	 * m_cb_seq (odd while writing). The main thread starts a new run of the clock by setting
	 * m_clock_start_host and then raising m_clock_gen; the callback starts counting afresh when
	 * it sees a generation it has not counted for yet.
	 */
	std::atomic<uint32_t> m_cb_seq{0};
	std::atomic<uint64_t> m_cb_gen{0};
	std::atomic<uint64_t> m_cb_samples{0};
	std::atomic<uint64_t> m_cb_host{0};
	std::atomic<uint32_t> m_cb_frames{0};

	std::atomic<uint64_t> m_clock_gen{0};
	std::atomic<uint64_t> m_clock_start_host{0};
	std::atomic<bool> m_clock_running{false};

	/// Whether the audio session was acquired for the running output unit.
	bool m_session_active{false};
	double m_synchronizerStartTime{0};

	AUD_LOCAL double clockElapsed() const;
	AUD_LOCAL void clockCount(const AudioTimeStamp* time_stamp, UInt32 number_frames);
	AUD_LOCAL void clockRestart();
	/// Activates the audio session if needed and starts the output unit.
	AUD_LOCAL void startOutput();
#else
	/// The CoreAudio clock referene.
	CAClockRef m_clock_ref;
	bool m_audio_clock_ready{false};
	double m_synchronizerStartTime{0};
#endif

	/**
	 * Mixes the next bytes into the buffer.
	 * \param data The CoreAudio device.
	 * \param flags Unused flags.
	 * \param time_stamp Unused time stamp.
	 * \param bus_number Unused bus number.
	 * \param number_frames Unused number of frames.
	 * \param buffer_list The list of buffers to be filled.
	 */
	AUD_LOCAL static OSStatus CoreAudio_mix(void* data, AudioUnitRenderActionFlags* flags, const AudioTimeStamp* time_stamp, UInt32 bus_number, UInt32 number_frames, AudioBufferList* buffer_list);

	// delete copy constructor and operator=
	CoreAudioDevice(const CoreAudioDevice&) = delete;
	CoreAudioDevice& operator=(const CoreAudioDevice&) = delete;

	AUD_LOCAL void preMixingWork(bool playing) override;
	void playing(bool playing) override;

public:
	/**
	 * Opens the CoreAudio audio device for playback.
	 * \param specs The wanted audio specification.
	 * \param buffersize The size of the internal buffer.
	 * \note The specification really used for opening the device may differ.
	 * \exception Exception Thrown if the audio device cannot be opened.
	 */
	CoreAudioDevice(DeviceSpecs specs, int buffersize = AUD_DEFAULT_BUFFER_SIZE);

	/**
	 * Closes the CoreAudio audio device.
	 */
	virtual ~CoreAudioDevice();

	virtual void seekSynchronizer(double time);
	virtual double getSynchronizerPosition();
	virtual void playSynchronizer();
	virtual void stopSynchronizer();

	/**
	 * Registers this plugin.
	 */
	static void registerPlugin();
};

AUD_NAMESPACE_END

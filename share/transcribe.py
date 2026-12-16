#!/usr/bin/env python3
"""Turn the speech of a video into WebVTT captions, for the transcribe task of tCMS.

Trog::Jobs::Transcribe runs this with the python of the virtual environment in
data/whisper, from the root of the install.  It prints one JSON object on its
standard output: "language", the code of the language, and "vtt", the
captions.  It reports a failure on its standard error, and exits with a status
that is not 0.

With --fetch, it only downloads the model to the --models directory, so that
the first job does not wait for the download.
"""

import argparse
import json
import os
import subprocess
import sys

RATE = 16000


def timestamp(seconds):
    """A time in seconds, as WebVTT writes it: HH:MM:SS.mmm."""
    millis = int(round(seconds * 1000))
    hours, millis = divmod(millis, 3600000)
    minutes, millis = divmod(millis, 60000)
    secs, millis = divmod(millis, 1000)
    return "%02d:%02d:%02d.%03d" % (hours, minutes, secs, millis)


def audio_of(video):
    """The sound of the video, mono at 16 kHz, as Whisper takes it.

    ffmpeg decodes it, because decode_audio() of faster-whisper fails with av
    19.1.0.  Only the file protocol is allowed, as in the transcode.
    """
    import numpy

    command = [
        "ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error",
        "-protocol_whitelist", "file", "-i", video,
        "-vn", "-ac", "1", "-ar", str(RATE), "-f", "s16le", "-",
    ]
    done = subprocess.run(command, stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=False)
    if done.returncode != 0:
        sys.stderr.write(done.stderr.decode("utf-8", "replace"))
        raise SystemExit("ffmpeg could not read the sound of %s" % video)
    return numpy.frombuffer(done.stdout, dtype=numpy.int16).astype(numpy.float32) / 32768.0


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--model", required=True, help="the name of a Whisper model, such as large-v3-turbo")
    parser.add_argument("--models", required=True, help="the directory that holds the downloaded models")
    parser.add_argument("--language", default="", help="the code of the language, or empty to detect it")
    parser.add_argument("--prompt", default="", help="words that the speech uses, such as names, to spell them right")
    parser.add_argument("--fetch", action="store_true", help="download the model, and do nothing else")
    parser.add_argument("video", nargs="?", help="the video to transcribe")
    args = parser.parse_args()

    # Before the import: huggingface_hub reads it when it loads.
    os.environ["HF_HOME"] = args.models
    from faster_whisper import WhisperModel

    model = WhisperModel(args.model, device="auto", compute_type="auto", download_root=args.models)
    if args.fetch:
        return 0
    if not args.video:
        parser.error("name the video to transcribe")

    # The VAD filter skips silence, where Whisper makes up words.  Without the
    # previous text as context, one wrong cue does not repeat in the next.
    segments, info = model.transcribe(
        audio_of(args.video),
        language=args.language or None,
        initial_prompt=args.prompt or None,
        vad_filter=True,
        condition_on_previous_text=False,
    )
    cues = ["WEBVTT", ""]
    for segment in segments:
        text = segment.text.strip()
        if text:
            cues.extend(["%s --> %s" % (timestamp(segment.start), timestamp(segment.end)), text, ""])

    json.dump({"language": info.language, "vtt": "\n".join(cues)}, sys.stdout)
    return 0


if __name__ == "__main__":
    sys.exit(main())

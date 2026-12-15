"""Generate a deterministic, synthetic test recording; not bundled in the app."""
import math
import random
import struct
import sys
import wave
random.seed(7)
rate = 44100
with wave.open(sys.argv[1], 'wb') as output:
    output.setnchannels(2)
    output.setsampwidth(2)
    output.setframerate(rate)
    frames = bytearray()
    for i in range(rate * 8):
        t = i / rate
        beat = t % 0.5
        kick = math.sin(2 * math.pi * (55 * beat + 9 * (1 - math.exp(-beat * 30)))) * math.exp(-beat * 18)
        hat = random.uniform(-1, 1) * math.exp(-(t % 0.25) * 180) * 0.16
        tone = math.sin(2 * math.pi * [130.81, 155.56, 174.61, 196][int(t) % 4] * t) * 0.12
        value = int(max(-1, min(1, kick * 0.55 + hat + tone)) * 32767)
        frames.extend(struct.pack('<hh', value, value))
    output.writeframes(frames)

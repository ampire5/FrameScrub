"""Write the frame-capture bench's 960 RGB24 frames (320×180) to stdout."""

import sys

WIDTH, HEIGHT = 320, 180
NUMBERS = ("abcdef", "bc", "abdeg", "abcdg", "bcfg", "acdfg", "acdefg", "abc", "abcdefg", "abcdfg")
SEGMENTS = {
    "a": (4, 0, 28, 5),
    "b": (28, 4, 5, 26),
    "c": (28, 31, 5, 26),
    "d": (4, 56, 28, 5),
    "e": (0, 31, 5, 26),
    "f": (0, 4, 5, 26),
    "g": (4, 28, 28, 5),
}


def fill_rect(pixels, x, y, width, height, color):
    line = bytes(color) * width
    for row in range(y, y + height):
        start = (row * WIDTH + x) * 3
        pixels[start:start + width * 3] = line


background = bytes((22, 38, 63)) * WIDTH * HEIGHT
for frame in range(960):
    pixels = bytearray(background)
    for bit in range(10):
        shade = 245 if frame & (1 << bit) else 17
        fill_rect(pixels, 30 + 26 * bit, 123, 20, 20, (shade, shade, shade))
    for position, digit in enumerate(f"{frame:04d}"):
        for segment in NUMBERS[int(digit)]:
            x, y, width, height = SEGMENTS[segment]
            fill_rect(pixels, 84 + 40 * position + x, 48 + y, width, height, (255, 247, 215))
    sys.stdout.buffer.write(pixels)

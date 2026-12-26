# plays a few raw frames with the libmpv given as the first argument
import ctypes, os, sys, tempfile, time

mpv = ctypes.CDLL(os.path.abspath(sys.argv[1]))
mpv.mpv_create.restype = ctypes.c_void_p
mpv.mpv_get_property_string.restype = ctypes.c_char_p
player = ctypes.c_void_p(mpv.mpv_create())

for option in sys.argv[2:]:
    name, value = option.split("=")
    assert mpv.mpv_set_option_string(player, name.encode(), value.encode()) == 0, option
assert mpv.mpv_initialize(player) == 0

with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as folder:
    clip = os.path.join(folder, "clip.y4m")
    with open(clip, "wb") as file:
        file.write(b"YUV4MPEG2 W320 H240 F25:1 Ip C420jpeg\n")
        for frame in range(100):
            file.write(b"FRAME\n" + bytes([frame * 2]) * (320 * 240) + b"\x80" * (320 * 120))
    command = (ctypes.c_char_p * 3)(b"loadfile", clip.encode(), None)
    assert mpv.mpv_command(player, command) == 0
    time.sleep(3)
    output = mpv.mpv_get_property_string(player, b"current-vo")
    position = mpv.mpv_get_property_string(player, b"time-pos")
    mpv.mpv_terminate_destroy(player)

print(f"output {output}, position {position}")
assert output and position and float(position) > 1

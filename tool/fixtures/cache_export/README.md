# Synthetic cache fixtures

Generated here from a solid green 90 × 160 color field and one second of silence. No downloaded media or credentials. The exact same H.264/AAC fixtures are used on all platforms so the LGPL desktop FFmpeg must only remux, not encode with libx264.

```sh
ffmpeg -hide_banner -loglevel error -y -f lavfi -i 'color=c=green:s=90x160:r=10:d=1' -an -c:v libx264 -pix_fmt yuv420p -movflags frag_keyframe+empty_moov video.mp4
ffmpeg -hide_banner -loglevel error -y -f lavfi -i 'anullsrc=r=44100:cl=mono' -t 1 -c:a aac -movflags frag_keyframe+empty_moov audio.m4a
```

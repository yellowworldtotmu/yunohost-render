# Run MediaMTX with real OBS

The free Render service opens one HTTP port. OBS needs a TCP port, so OBS cannot send a live stream to it.

Use any host with a public IP and open TCP ports (a VPS or a free VM). This folder has a small MediaMTX setup for real OBS.

## Start it

```sh
docker compose up -d
```

Open these ports in the host firewall: 1935 (RTMP), 8554 (RTSP), 8888 (HLS), 8889 (WebRTC).

## OBS settings

- Service: Custom
- Server: `rtmp://YOUR-HOST:1935/`
- Stream key: `gtv`

## Viewer link

- `http://YOUR-HOST:8888/gtv/index.m3u8`
- Player page: `http://YOUR-HOST:8888/gtv/`

## Use this server with the Render site

Add a Render environment variable `PUBLIC_RTMP=YOUR-HOST:1935` to the web service. The `/obs` page then shows `rtmp://YOUR-HOST:1935/` as the live address.

The same `mediamtx.yml` is in this folder. It has the `gtv` and `obs` streams and a test stream.

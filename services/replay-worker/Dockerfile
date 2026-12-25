# MixCam Replay Worker (Stage 1) — LGPL-2.1+ FFmpeg policy (ADR-005)
# IMPORTANT: Debian's default `apt-get install ffmpeg` is compiled with `--enable-gpl`.
# For production distribution, replace the builder stage with a custom LGPL FFmpeg
# compiled strictly with `--disable-gpl --disable-nonfree --enable-libopenh264`
# (and hardware encoders such as NVENC/QSV/VAAPI as applicable).
FROM python:3.12-slim

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1

WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

RUN useradd --create-home --uid 10002 mixcam \
    && mkdir -p /app/data/exports /recordings \
    && chown -R mixcam:mixcam /app

COPY --chown=mixcam:mixcam worker.py ./

USER mixcam
CMD ["python", "worker.py"]

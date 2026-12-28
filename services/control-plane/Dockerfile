FROM python:3.12-slim

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1

WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

RUN useradd --create-home --uid 10001 mixcam \
    && mkdir -p /app/data \
    && chown -R mixcam:mixcam /app

COPY --chown=mixcam:mixcam accelerator.py mdns_advertiser.py pgm_output.py config.py security.py validator.py store.py server.py send_test_event.py entrypoint.py ./

USER mixcam
EXPOSE 8080 8443

HEALTHCHECK --interval=30s --timeout=5s --start-period=5s --retries=3 \
  CMD python -c "import os, urllib.request, ssl; p=os.getenv('MIXCAM_PORT','8080'); s='https' if os.getenv('MIXCAM_TLS_CERTFILE') else 'http'; ctx=ssl._create_unverified_context() if s=='https' else None; urllib.request.urlopen(f'{s}://127.0.0.1:{p}/health', timeout=3, context=ctx)"

CMD ["python", "entrypoint.py"]

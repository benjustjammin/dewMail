FROM python:3.12-alpine
# HTTP/2 and signing, for Apple's push service.
RUN pip install --no-cache-dir "httpx[http2]==0.28.*" "pyjwt[crypto]==2.*"
COPY track.py /app/track.py
RUN adduser -D -u 10001 dewmail && mkdir /data && chown dewmail /data
USER dewmail
VOLUME /data
CMD ["python3", "-u", "/app/track.py"]

FROM python:3.12-alpine
COPY track.py /app/track.py
RUN adduser -D -u 10001 dewmail && mkdir /data && chown dewmail /data
USER dewmail
VOLUME /data
CMD ["python3", "-u", "/app/track.py"]

FROM python:3.12-slim AS base
ENV PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1 ENERGY_DB=/data/victronink.sqlite3
WORKDIR /app
COPY requirements.txt .
RUN python -m pip install --no-cache-dir --disable-pip-version-check -r requirements.txt \
    && python -m pip check \
    && install -d -m 0700 -o 10001 -g 10001 /data
COPY main.py register.py database.py display.py energy.py phone.py provider.py ./
COPY migrations/*.sql ./migrations/
USER 10001:10001

FROM base AS checks
COPY test_*.py ./
RUN python -m unittest discover -q && touch /tmp/tested

FROM base AS service
COPY --from=checks /tmp/tested /app/tested
EXPOSE 8000
HEALTHCHECK --interval=30s --timeout=5s --start-period=10s --retries=3 \
  CMD ["python", "-c", "from http.client import HTTPConnection; c=HTTPConnection('127.0.0.1',8000,timeout=3); c.request('GET','/health'); raise SystemExit(c.getresponse().status!=200)"]
CMD ["python","-m","uvicorn","main:create_app","--factory","--workers","1","--host","0.0.0.0","--port","8000","--no-access-log"]

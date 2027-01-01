FROM python:3.13-slim
ENV PYTHONUNBUFFERED=1 PYTHONDONTWRITEBYTECODE=1
WORKDIR /srv
# kinit: comprueba las contraseñas contra el Directorio Activo. ssh: solo lo usa el agente.
RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends krb5-user openssh-client \
    && rm -rf /var/lib/apt/lists/*
COPY requirements.txt .
RUN pip install --no-cache-dir --disable-pip-version-check --root-user-action=ignore -r requirements.txt
COPY app app
# Donde «api» guarda los encendidos fallidos: el volumen nace con este dueño.
RUN install -d -o 10001 -g 10001 -m 0700 /estado
USER 10001:10001
# Un solo proceso: las sesiones y el estado de los equipos viven en memoria.
CMD ["uvicorn", "app.main:app", "--host", "127.0.0.1", "--port", "8000", \
     "--proxy-headers", "--forwarded-allow-ips", "127.0.0.1", \
     "--timeout-graceful-shutdown", "2", "--no-access-log"]

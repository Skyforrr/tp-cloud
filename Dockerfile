# Étape 1 : build
FROM python:3.12-slim AS build

# On installe les dépendances dans un venv isolé
RUN python -m venv /opt/venv
ENV PATH="/opt/venv/bin:$PATH"

# Les dépendances d'abord
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

# Étape 2 : runtime
FROM python:3.12-slim

# Installer les mises à jour de sécurité de Debian dans l'image finale.
RUN apt-get update \
 && apt-get upgrade -y --no-install-recommends \
 && rm -rf /var/lib/apt/lists/*

ENV PATH="/opt/venv/bin:$PATH" \
    PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1

# Utilisateur sans privilège, propriétaire du dossier de travail
RUN useradd --uid 10001 --no-create-home app \
 && mkdir /app && chown 10001 /app
WORKDIR /app

COPY --from=build /opt/venv /opt/venv
COPY --chown=10001 app/ ./app/
COPY --chown=10001 models/ ./models/

USER 10001
EXPOSE 8000
CMD ["uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "8000"]

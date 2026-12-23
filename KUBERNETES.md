# Étape 3 — Kubernetes sur Docker Desktop

## 1. Préparer Docker Desktop

Utilisez [Docker Desktop](https://docs.docker.com/desktop/use-desktop/kubernetes#enable-kubernetes) avec le client `kubectl`. Exécutez les commandes depuis la racine du dépôt.

1. Ouvrez **Kubernetes** dans la barre latérale.
2. Cliquez sur **Create cluster**, choisissez **kubeadm**, puis cliquez sur **Create**.
3. Attendez la fin du démarrage. Sur les anciennes versions de Docker Desktop, passez par **Settings → Kubernetes → Enable Kubernetes → Apply & restart**.

Lancez les deux premières commandes et vérifiez que le nœud est `Ready` et qu'une classe de stockage est marquée `(default)`. Construisez ensuite l'image locale et créez le namespace du projet.

```sh
kubectl --context docker-desktop get nodes
kubectl --context docker-desktop get storageclass
docker build -t sentiment-api:k8s .
kubectl --context docker-desktop apply -f k8s/namespace.yaml
```

## 2. Déployer

Utilisez le bloc adapté à votre terminal. Il génère un mot de passe aléatoire à la première installation et conserve le Secret existant aux lancements suivants. Gardez le Secret avec le PVC, car PostgreSQL réutilise les identifiants de la première initialisation.

### macOS et Linux avec Bash ou Zsh

Vérifiez que `openssl` est installé. Ce bloc transmet directement les identifiants à `kubectl` par l’entrée standard.

```bash
(
  set -e
  set -o pipefail
  existing=$(kubectl --context docker-desktop -n tp-cloud-sentiment get secret postgres-credentials --ignore-not-found -o name)
  if [ -z "$existing" ]; then
    password=$(openssl rand -hex 24)
    printf 'POSTGRES_USER=sentiment\nPOSTGRES_PASSWORD=%s\n' "$password" |
      kubectl --context docker-desktop -n tp-cloud-sentiment create secret generic postgres-credentials --from-env-file=/dev/stdin
  fi
)
```

### Windows avec PowerShell

```powershell
$existing = kubectl --context docker-desktop -n tp-cloud-sentiment get secret postgres-credentials --ignore-not-found -o name
if ($LASTEXITCODE -ne 0) { throw 'Lecture du Secret impossible.' }
if (-not $existing) {
    $tempSecret = New-TemporaryFile
    try {
        [IO.File]::WriteAllLines($tempSecret.FullName, @('POSTGRES_USER=sentiment', ('POSTGRES_PASSWORD=' + [guid]::NewGuid().ToString('N'))))
        kubectl --context docker-desktop -n tp-cloud-sentiment create secret generic postgres-credentials --from-env-file $tempSecret.FullName
        if ($LASTEXITCODE -ne 0) { throw 'Création du Secret impossible.' }
    } finally {
        [IO.File]::Delete($tempSecret.FullName)
    }
}
```

### Tous les systèmes

Appliquez les manifestes dans cet ordre. Si une commande échoue, arrêtez-vous à cette étape.

```sh
kubectl --context docker-desktop apply -f k8s/configmap.yaml -f k8s/postgres.yaml
kubectl --context docker-desktop -n tp-cloud-sentiment rollout status deployment/postgres --timeout=180s
kubectl --context docker-desktop apply -f k8s/api.yaml
kubectl --context docker-desktop -n tp-cloud-sentiment rollout status deployment/sentiment-api --timeout=180s
kubectl --context docker-desktop -n tp-cloud-sentiment get deployments,pods,services,pvc
```

## 3. Vérifier que l'API répond

Vérifiez que `sentiment-api` affiche `2/2` et que le PVC `postgres-data` est `Bound`. Ouvrez [la page de test](http://localhost:8080), soumettez un avis et vérifiez qu'il apparaît dans [l'historique](http://localhost:8080/history?limit=1).

## 4. Tester la suppression d'un pod de l'API

**Terminal 1.** Avec les deux réplicas prêts, envoyez une requête par seconde au Service.

Sous macOS ou Linux avec Bash ou Zsh, lancez cette boucle. Arrêtez-la avec `Ctrl+C` une fois les deux réplicas à nouveau prêts.

```bash
while true; do
  printf '%s ' "$(date +%T)"
  curl -sS --max-time 3 -o /dev/null -w 'HTTP %{http_code}\n' http://localhost:8080/health
  sleep 1
done
```

Sous Windows avec PowerShell, lancez ce test d’une minute.

```powershell
1..60 | ForEach-Object {
    try {
        $r = Invoke-WebRequest http://localhost:8080/health -UseBasicParsing -DisableKeepAlive -TimeoutSec 3
        "$(Get-Date -Format HH:mm:ss) HTTP $($r.StatusCode)"
    } catch {
        "$(Get-Date -Format HH:mm:ss) ECHEC $($_.Exception.Message)"
    }
    Start-Sleep -Seconds 1
}
```

**Terminal 2.** Pendant que les requêtes défilent, supprimez un seul pod de l'API et observez son remplacement. `Ctrl+C` arrête l'affichage.

Sous macOS ou Linux avec Bash ou Zsh, utilisez les commandes suivantes.

```bash
(
  set -e
  pod=$(kubectl --context docker-desktop -n tp-cloud-sentiment get pods -l app=sentiment-api -o 'jsonpath={.items[0].metadata.name}')
  kubectl --context docker-desktop -n tp-cloud-sentiment delete pod "$pod" --wait=false
  kubectl --context docker-desktop -n tp-cloud-sentiment get pods -l app=sentiment-api -w
)
```

Sous Windows avec PowerShell, utilisez ce bloc.

```powershell
$pod = kubectl --context docker-desktop -n tp-cloud-sentiment get pods -l app=sentiment-api -o 'jsonpath={.items[0].metadata.name}'
kubectl --context docker-desktop -n tp-cloud-sentiment delete pod $pod --wait=false
kubectl --context docker-desktop -n tp-cloud-sentiment get pods -l app=sentiment-api -w
```

Dans Docker Desktop, `2/2` correspond aux réplicas prêts du Deployment. Le remplacement peut être assez rapide pour que l'interface affiche `2/2` à chaque rafraîchissement. Dans le terminal 2, repérez le nom du pod supprimé et celui du nouveau pod. La colonne `READY` affiche `1/1` pour chaque pod prêt.

Le test réussit si les réponses restent à `HTTP 200` et qu'un nouveau pod apparaît avec un nom différent et l'état `1/1 Running`. Pour le rapport, capturez les deux terminaux pendant le test.

## Choix

- La **readiness** sur `/health` vérifie aussi PostgreSQL. Si la base devient inaccessible depuis un pod, le Service cesse de lui envoyer des requêtes.
- La **liveness** sur `/health/live` vérifie que l'API répond. Une panne de la base ne déclenche donc pas de redémarrage en boucle des pods de l'API.
- Le PVC `postgres-data` conserve l'historique lors du remplacement du pod PostgreSQL. Pour le vérifier, soumettez un avis, lancez `kubectl --context docker-desktop -n tp-cloud-sentiment rollout restart deployment/postgres`, puis consultez l'historique une fois la base prête.

Les manifestes sont dans [`k8s/`](k8s/). Si vous modifiez le modèle ou les pannes simulées dans la ConfigMap, réappliquez-la puis redémarrez le Deployment `sentiment-api` avec `kubectl rollout restart` sur le même contexte et namespace.

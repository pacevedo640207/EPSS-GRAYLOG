# Guía: Crear el proyecto en GitLab y subir el código

Instrucciones paso a paso para crear el repositorio `epss-graylog-updater`
en tu GitLab self-hosted y subir los scripts desde el servidor de producción.

---

## Parte 1 — Crear el proyecto en GitLab (interfaz web)

1. Accede a tu GitLab: `https://TU-GITLAB`
2. Haz clic en **New project** → **Create blank project**
3. Rellena:

   | Campo | Valor sugerido |
   |---|---|
   | Project name | `epss-graylog-updater` |
   | Project slug | `epss-graylog-updater` (se rellena solo) |
   | Visibility | **Private** (recomendado — los scripts contienen rutas internas) |
   | Initialize with README | ❌ Desmarcar (subiremos el nuestro) |

4. Haz clic en **Create project**
5. Anota la URL SSH del repositorio que aparece en la página:
   `git@TU-GITLAB:TU-GRUPO/epss-graylog-updater.git`

---

## Parte 2 — Configurar acceso SSH desde el servidor (una sola vez)

Estos pasos se ejecutan en el **servidor de producción** (donde corre el docker-compose).

### 2.1 Comprobar si ya existe una clave SSH

```bash
ls -la ~/.ssh/id_*.pub 2>/dev/null || echo "No hay clave SSH"
```

### 2.2 Crear clave SSH si no existe

```bash
ssh-keygen -t ed25519 -C "epss-updater@$(hostname)" -f ~/.ssh/id_ed25519 -N ""
```

### 2.3 Mostrar la clave pública para copiarla a GitLab

```bash
cat ~/.ssh/id_ed25519.pub
```

### 2.4 Añadir la clave a GitLab

1. En GitLab → menú de usuario (esquina superior derecha) → **Preferences**
2. **SSH Keys** → **Add new key**
3. Pega el contenido de `id_ed25519.pub`
4. Título sugerido: `epss-server-produccion`
5. Expiration date: opcional, puedes dejarlo en blanco
6. Haz clic en **Add key**

### 2.5 Verificar la conexión SSH con GitLab

```bash
ssh -T git@TU-GITLAB
# Respuesta esperada: "Welcome to GitLab, @tu-usuario!"
```

---

## Parte 3 — Subir los scripts al repositorio

Ejecutar en el servidor de producción desde el directorio donde están los scripts.

```bash
# Ir al directorio donde están los ficheros descargados
cd /opt/OSSIEM/epss-graylog-updater   # o donde los hayas colocado

# Inicializar git (si el directorio aún no es un repositorio)
git init
git branch -M main

# Configurar identidad (solo si es la primera vez en este servidor)
git config user.name  "Tu Nombre"
git config user.email "tu@email.com"

# Añadir todos los ficheros
git add epss_prepare.py
git add epss_update_graylog.sh
git add .gitignore
git add README.md

# Verificar qué se va a commitear (el CSV NO debe aparecer)
git status

# Primer commit
git commit -m "feat: scripts de actualización automática de EPSS para Graylog

- epss_prepare.py: descarga el dataset de empiricalsecurity.com,
  extrae la fecha de actualización del comentario de cabecera y
  genera un CSV limpio con columna epss_date añadida
- epss_update_graylog.sh: instala el CSV en el volumen Docker,
  aplica chmod a+r y reinicia el servicio Graylog con healthcheck"

# Conectar con el repositorio remoto en GitLab
git remote add origin git@TU-GITLAB:TU-GRUPO/epss-graylog-updater.git

# Subir
git push -u origin main
```

---

## Parte 4 — Flujo de trabajo para cambios futuros

Cuando modifiques cualquiera de los scripts en el servidor:

```bash
cd /opt/OSSIEM/epss-graylog-updater

# Ver qué ha cambiado
git diff

# Añadir y commitear
git add epss_update_graylog.sh        # o epss_prepare.py
git commit -m "fix: descripción del cambio"

# Subir a GitLab
git push
```

Para actualizar el servidor desde GitLab (si editas desde la web o desde otro equipo):

```bash
cd /opt/OSSIEM/epss-graylog-updater
git pull
```

---

## Parte 5 — Ubicación final recomendada en el servidor

```
/opt/OSSIEM/
├── docker-compose.yml
├── graylog/
│   ├── epss/
│   │   └── epss_scores.csv          ← generado por el script (no versionado)
│   ├── graylog.conf
│   └── ...
└── epss-graylog-updater/            ← repositorio git clonado aquí
    ├── epss_prepare.py
    ├── epss_update_graylog.sh
    ├── .gitignore
    └── README.md
```

Entrada de cron apuntando a la ruta del repositorio:

```cron
0 2 * * * /opt/OSSIEM/epss-graylog-updater/epss_update_graylog.sh >> /var/log/epss_update.log 2>&1
```

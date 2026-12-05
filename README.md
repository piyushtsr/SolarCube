# SolarCube

SolarCube tracks rooftop solar installation jobs with Rails, SQLite, server-rendered HTML, and Hotwire.

## Local setup

Run these from the project root. The Ruby version is pinned in `.ruby-version`. If you already have the pinned Ruby and Bundler available on your shell path, you can omit `mise exec --`.

```sh
mise install ruby@3.4.13
mise exec -- bin/setup --skip-server
mise exec -- bin/rails server
```

Open [http://localhost:3000](http://localhost:3000). For later schema updates in an existing checkout, run `mise exec -- bin/rails db:prepare`.

## Optional development demo

In a second terminal, run:

```sh
SOLARCUBE_DEMO=1 mise exec -- bin/rails db:seed
```

Choose a password at the hidden prompt. It applies to both newly created demo accounts. The demo only runs in development with this flag. Rerunning it keeps existing demo passwords, job assignments, and checklist progress. For a local automated run, provide `SOLARCUBE_DEMO_PASSWORD` through the process environment.

| Account | Sign-in email |
| --- | --- |
| Coordinator | `coordinator@solarcube.example` |
| Technician | `technician@solarcube.example` |

Both accounts belong to **SolarCube Demo Installer**. Use the password you chose to sign in at [http://localhost:3000/session/new](http://localhost:3000/session/new).

1. As the coordinator, open **Demo Rooftop Customer**, select the demo technician, and save the assignment. You can also create a new job and add checklist items yourself.
2. In a private browser window, sign in as the technician. Open the assigned job, complete the checklist, and upload a JPEG or PNG up to 10 MB. Then select **Submit for review**.
3. In the coordinator window, refresh the job and approve it. Select **Download handover PDF** and open the downloaded report. If you send it back with a note first, the technician can make changes and submit again.

Run the Rails suite with:

```sh
mise exec -- bin/rails test
```

## Local data and persistence

| Environment | SQLite | Active Storage files |
| --- | --- | --- |
| Development | `storage/development.sqlite3` | Keyed files under `storage/` |
| Test | `storage/test.sqlite3` | `tmp/storage/` |
| Production with the current local disk configuration | `storage/production.sqlite3`, `storage/production_cache.sqlite3`, `storage/production_queue.sqlite3`, and `storage/production_cable.sqlite3` | Keyed files under `storage/` |

Active Storage keeps attachment metadata and file keys in the main SQLite database. On a host using the current configuration, persist the entire `storage/` directory so the SQLite databases and uploaded files survive restarts and deploys. Keep the test database and test uploads disposable.

## Production release check

With Docker running, use the same check locally that the GitHub Actions workflow defines:

```sh
mise exec -- bin/release-check
```

The command runs the Rails suite against a temporary SQLite database, builds the production `Dockerfile`, and starts the resulting image on a loopback-only port. It supplies a temporary `SECRET_KEY_BASE` and a fresh Docker volume at `/rails/storage`. The image entrypoint runs `db:prepare`. The check requires an HTTP 2xx response from `/up` within 90 seconds and verifies that the runtime database has no staff accounts or photo blobs. On failure it prints the container startup logs. It removes the container and temporary volume on exit.

The command prints **Built local image ID** and **Booted local image ID** and checks that they match. It leaves the image available for inspection with `docker image inspect <IMAGE_ID>`. If the tests already ran, use `bin/release-check --skip-tests` for the image and boot check alone.

GitHub Actions has a Rails test job and a release check that builds from the tested commit. The CI build prints that commit SHA and adds it as the image's `org.opencontainers.image.revision` label. Activation is pending because the Rails workflow is still absent from GitHub. The workflow builds and checks the image without publishing it to a registry.

For deployment, mount persistent storage at `/rails/storage` for the SQLite databases and uploaded photos described above. Supply production secrets at runtime. The smoke check uses disposable storage and runtime configuration.

## Staging deployment

The staging configuration uses Docker Compose and Caddy on one Docker host. It reuses the production image and its database-preparing entrypoint. The generated Kamal configuration contains placeholder host and registry values.

### First release

For a first hosted staging release on DigitalOcean, follow the [DigitalOcean Droplet walkthrough](docs/digitalocean-staging.md).

Staging needs a Docker host you can access over SSH, a dedicated DNS name pointing at that host, and inbound TCP ports 80 and 443 for HTTPS. It also needs a container registry repository with push access for the release operator and pull access for the host. For a private GHCR repository, set up those access rights and authenticate Docker on the relevant machines. Keep staging on its own host or give its proxy exclusive use of those ports. No host, hostname, or registry repository is configured in this checkout.

Check the target Docker host architecture with `docker version --format '{{.Server.Arch}}'`. For an AMD64 host, run the following on a builder that can build and run AMD64 containers. Use `linux/arm64` for an ARM64 host.

```sh
RELEASE_PLATFORM=linux/amd64 mise exec -- bin/release-check
```

From the release machine, copy the **Booted local image ID** from that check. Replace the registry repository, release tag, and image ID below. Tag and push that exact image.

```sh
repository=ghcr.io/YOUR_NAMESPACE/solarcube
release_ref="$repository:staging-YOUR_RELEASE_TAG"
image_id=sha256:YOUR_BOOTED_LOCAL_IMAGE_ID
docker tag "$image_id" "$release_ref"
docker push "$release_ref"
docker buildx imagetools inspect "$release_ref"
```

Copy the top-level registry **Digest**. Staging uses the immutable `repository@sha256:...` reference, while the local image ID identifies the image the release check booted.

On the staging host, check out the repository and create the following runtime file **only for first setup**. Replace the hostname and digest reference. Keep the file outside the checkout and retain the generated key across releases.

```sh
umask 077
mkdir -p "$HOME/.config/solarcube"
{
  printf '%s\n' 'STAGING_HOSTNAME=staging.example.com'
  printf '%s\n' 'STAGING_IMAGE=ghcr.io/YOUR_NAMESPACE/solarcube@sha256:YOUR_REGISTRY_DIGEST'
  printf 'STAGING_SECRET_KEY_BASE=%s\n' "$(openssl rand -hex 64)"
} > "$HOME/.config/solarcube/staging.env"

bin/staging pull
bin/staging up --detach --wait --wait-timeout 120
curl --fail --retry 12 --retry-all-errors --retry-delay 2 https://staging.example.com/up
```

Caddy obtains the certificate for the staging hostname and serves HTTPS. Only Caddy publishes host ports. On every app start, the image entrypoint runs `bin/rails db:prepare` against the mounted staging database before starting Rails.

| Staging volume | Container path | Contents to persist |
| --- | --- | --- |
| `solarcube_staging_storage` | `/rails/storage` | `production.sqlite3`, `production_cache.sqlite3`, `production_queue.sqlite3`, `production_cable.sqlite3`, and keyed Active Storage uploads |
| `solarcube_staging_tls` | `/data` in Caddy | TLS certificates and ACME account state |

### Staging-only accounts and verification

On the host, create accounts once with synthetic addresses. Enter a different password for each account at its hidden prompt.

```sh
bin/staging exec app bin/rails runner '
  require "io/console"
  abort "Expected staging" if ENV["SOLARCUBE_STAGING_HOST"].blank?
  terminal = IO.console or abort "Run in a terminal"
  coordinator_password = terminal.getpass("Staging coordinator password: ")
  technician_password = terminal.getpass("Staging technician password: ")
  Organization.transaction do
    organization = Organization.create!(name: "Staging Installer")
    organization.users.create!(email_address: "coordinator@staging.example", role: :coordinator, password: coordinator_password)
    organization.users.create!(email_address: "technician@staging.example", role: :technician, password: technician_password)
  end
'
```

Sign in over HTTPS as the coordinator. Create a synthetic job, assign the staging technician, and add a checklist item. Sign in as the technician to complete the item and upload a test photo. Replace the Rails container using the same digest:

```sh
bin/staging up --detach --wait --wait-timeout 120 --no-deps --force-recreate app
curl --fail https://staging.example.com/up
```

Reopen the job and confirm its assignment, completed checklist item, and photo are still available. Use `bin/staging logs --tail 100 app proxy` if startup or HTTPS fails.

### Future releases

Repeat the architecture-specific release check, tag and push the verified image, and update only `STAGING_IMAGE` in the staging runtime file to the new digest. On the host, run `bin/staging pull app` and `bin/staging up --detach --wait --wait-timeout 120`, then check HTTPS `/up` and the existing synthetic job. Keep the staging secret and both named volumes across releases.

### Record and roll back a staging release

Before switching images, record the running registry reference and the resolved Docker image ID. Keep the previous digest available in the registry. Compare `db/schema.rb`, the auxiliary schemas, and `db/migrate/` for the two releases, and confirm the previous app can still read and write the schema the newer release will leave behind.

```sh
release_log="$HOME/.config/solarcube/staging-releases.log"
printf '\nBefore release %s\n' "$(date -u +%FT%TZ)" | tee -a "$release_log"
bin/staging release | tee -a "$release_log"
```

Take a storage backup using the command below, then set `STAGING_IMAGE` in the staging runtime file to the new verified `repository@sha256:...` and run:

```sh
bin/staging pull app
bin/staging up --detach --wait --wait-timeout 120 --no-deps app
curl --fail https://staging.example.com/up
bin/staging release | tee -a "$release_log"
```

To roll back, set `STAGING_IMAGE` to the recorded **previous** registry reference and run the same three deployment and health commands. Run `bin/staging release` again and check that `running_reference` matches the previous digest. Sign in, save a checklist change, and reopen an existing evidence photo.

An app rollback replaces the Rails container while keeping the staging SQLite and photo volume attached. It does not reverse migrations. A newer migration that removes a column the older app writes to, or adds a required column without a default, can break the older app even when `/up` is healthy. Use backward-compatible changes across the rollback window and verify a real write. If the schema is incompatible, use a compatible fix or rehearse a separate data recovery plan before touching staging storage.

### Back up and restore the staging storage

Run the backup from the staging host during a short maintenance window. The command stops the app and its embedded queue worker, archives the entire Docker volume read-only, and restarts the same container. This copies the SQLite databases, any WAL files, and the attachment bytes together. Keep the archive private and avoid running a release or another storage operation during the backup.

```sh
umask 077
mkdir -p "$HOME/.local/share/solarcube/staging-backups"
archive="$HOME/.local/share/solarcube/staging-backups/storage-$(date -u +%Y%m%dT%H%M%SZ).tar.gz"
bin/staging backup "$archive"
curl --fail --retry 12 --retry-all-errors --retry-delay 2 https://staging.example.com/up
```

Restore into a fresh Docker volume on a disposable Docker environment. Use the recorded image digest that is compatible with the backup. The restore uses a new runtime secret and exposes Rails only on loopback.

```sh
restore_image=ghcr.io/YOUR_NAMESPACE/solarcube@sha256:YOUR_VERIFIED_DIGEST
docker pull "$restore_image"
restore_volume=$(docker volume create)

docker run --rm --network none --interactive --user 0 --entrypoint sh \
  --mount "type=volume,source=$restore_volume,destination=/rails/storage" \
  "$restore_image" -ec '
    test -z "$(find /rails/storage -mindepth 1 ! -name .keep -print -quit)"
    tar --numeric-owner -xzf - -C /rails/storage
  ' < "$archive"

restore_container=$(SECRET_KEY_BASE="$(openssl rand -hex 64)" docker run --detach \
  --publish 127.0.0.1::80 --env SECRET_KEY_BASE \
  --mount "type=volume,source=$restore_volume,destination=/rails/storage" "$restore_image")
restore_url="http://$(docker port "$restore_container" 80/tcp)"
curl --fail --retry 12 --retry-all-errors --retry-delay 2 "$restore_url/up"
docker exec "$restore_container" sqlite3 -readonly /rails/storage/production.sqlite3 \
  'PRAGMA integrity_check; PRAGMA foreign_key_check;'
printf 'Open %s/jobs in your browser\n' "$restore_url"
```

Sign in with the staging-only accounts. Verify the restored job, checklist state, and photo. Then remove only the disposable resources:

```sh
docker rm --force "$restore_container"
docker volume rm "$restore_volume"
```

### Local staging drill results

Public staging was unavailable, so the drill used an isolated local Compose stack over HTTPS with disposable volumes and synthetic records. The previous Step 17 image was rebuilt locally. Both ARM64 images passed the release check with **47 tests and 642 assertions** each. The primary and auxiliary schema files and all migrations matched byte for byte.

| Release | Verified local Docker image ID |
| --- | --- |
| Previous | `sha256:ac8c3a606a488702cb85667fca7444996d72f5520487e1679c5bea7c8fee04ad` |
| Newer | `sha256:50671710425c79a0df8ea2888682552ee393e8d646d41f769072286f2a26a93d` |

The browser drill created a test job and uploaded a PNG, then deployed the newer image and rolled back to the previous one. Each replacement matched the expected image ID, reused the same volume, and returned HTTP 200 from HTTPS `/up`. A checklist completion made on the newer release survived rollback. The previous release saved a reopen, and the photo bytes matched across both releases.

The stopped-volume archive restored into a separate Docker volume and loopback-only Rails container. All four SQLite databases passed integrity and foreign-key checks. Signing in to the restored app showed the same job, checklist state, and matching photo bytes. The rehearsal and restore containers and volumes were removed afterward. The images were never published, so there are no registry digests or public staging URL for this drill.

## Diagnose photo uploads and handover PDFs

The Rails staging container writes to stdout. Photo uploads and handover PDF requests emit one `solarcube.operation` JSON event with the operation name, request ID, duration in milliseconds, HTTP status, and outcome. With a pinned staging image, the event also carries its `release_digest`. The operation events omit customer and job details, filenames, file contents, credentials, signed URLs, and exception messages.

For a report such as “my upload failed,” get the request ID from the upload error or the request’s `X-Request-ID` response header in the browser’s Network panel. Ask for the approximate time and operation. A failed storage upload shows a request ID in the page. Search the staging Rails logs by that ID:

```sh
request_id=PASTE_REQUEST_ID
bin/staging logs --since 30m --no-color app | grep -F "\"request_id\":\"$request_id\""
```

| Signal | What to check |
| --- | --- |
| `photo_upload` with `success` and HTTP 303 | Rails saved the upload and redirected to the job. |
| `rejected` | Check the HTTP status and user-facing error. HTTP 422 can indicate invalid photo input or a job that has entered review. |
| `failure` with HTTP 503 on upload | Check `error_class` for a disk error. On the staging host, check free space, inodes, and the mounted volume at `/rails/storage`. The rejected upload leaves existing photos in place. |
| `handover_pdf` with `partial_success` | A PDF was returned with one or more skipped images. Check `skipped_photos` and `photo_error_classes`. |
| High `duration_ms` | Compare events for the same operation and release. This measures Rails controller time, including disk writes or PDF rendering. Compare it with browser timing for delays in transferring the upload body or downloading the response. |

If there’s no matching event, check the time window and the app and proxy logs with `bin/staging logs --since 30m app proxy`. Requests that fail before reaching the Rails controller have no operation event. Keep staging at the default `info` log level for routine diagnosis. Use `bin/staging release` to compare the current image pin with the digest in a historical event. The project currently uses searchable logs and has no metrics backend or error tracker configured.

## Synthetic load test

Run this on a local machine with Docker, Ruby via mise, and Node.js 22 or newer:

```sh
mise exec -- bin/load-test
```

The harness builds and smoke-checks the production image, then starts a separate loopback-only container with a disposable database and upload volume. It seeds synthetic accounts, uses the Rails sign-in endpoint to establish their sessions, and gives each technician a separate assigned job. The test does not accept a remote target. To reuse an already verified local image or change the sample count:

```sh
LOAD_TEST_IMAGE=sha256:YOUR_VERIFIED_LOCAL_IMAGE_ID LOAD_TEST_ITERATIONS=12 mise exec -- bin/load-test
```

At each level, each technician opens their job, toggles a checklist item through the Turbo Stream action, and uploads a synthetic PNG. The PDF phase runs separately using a read-only approved job with a photo. The harness checks HTTP responses and verifies final checklist states, attachment counts, and stored photo hashes before removing the container and volume.

The ramp starts at 1 user and increases to 5, 10, and 20. It stops escalating at a level with at least 1% errors or a successful p95 above both 750 ms and five times that operation’s one-user p95. Each request times out after 10 seconds. The default of 12 iterations gives 12 successful samples per operation at baseline if every call succeeds. The test reuses assigned jobs across levels, so the first jobs accumulate photos through the ramp.

The results directory contains JSON lines with p95 client response time, error percentage, and successful operations per second over each phase’s wall time. It also contains sampled Docker CPU and memory usage, Rails logs correlated by the load-test request IDs, and the persistence check. These are local measurements from a closed-loop workload without browser think time.

### Local load-test result

The measured run used a warmed, isolated ARM64 production container with one Puma process, three request threads, Solid Queue, local SQLite, and a 442,955-byte PNG. Two single-user iterations warmed each phase before the reported 1-user baseline. The run used 12 measured iterations per user and reached all four levels. Every operation had a **0% error rate**, and the database and attachment checks passed for all 20 jobs.

| Users | Open job p95 / ops/s | Save checklist p95 / ops/s | Upload photo p95 / ops/s | Handover PDF p95 / ops/s |
| ---: | ---: | ---: | ---: | ---: |
| 1 | 30.2 ms / 23.07 | 20.3 ms / 23.07 | 34.3 ms / 23.07 | 63.9 ms / 27.81 |
| 5 | 38.7 ms / 46.65 | 49.4 ms / 46.65 | 90.9 ms / 46.65 | 125.0 ms / 53.61 |
| 10 | 80.4 ms / 60.74 | 70.7 ms / 60.74 | 115.9 ms / 60.74 | 238.6 ms / 53.22 |
| 20 | 116.8 ms / 62.59 | 119.1 ms / 62.59 | 200.2 ms / 62.59 | 671.1 ms / 48.92 |

PDF throughput was the first to flatten. From 5 to 10 users it stayed around 53 PDFs/s while client p95 nearly doubled. At 20, PDF p95 was 671.1 ms in the client, 666 ms in Thruster, and 89.2 ms in the Rails controller. The 20-user PDF phase sampled up to about 185% container CPU and about 12% of the available container memory. The logs showed no SQLite busy or locked errors.

Most of the PDF tail latency was outside the timed controller. Queueing at the single Puma process is a candidate, but these measurements do not isolate Puma wait time from proxy overhead or competing background image analysis. The next experiment is to rerun the same PDF ramp with two Puma workers, keeping three threads per worker and the same fixture, and compare throughput and the proxy-to-controller timing gap. No hosted staging target was used.

### Step 21: Two Puma workers on staging

The staging Compose service now defaults to two Puma workers with three threads each. The PDF download stays synchronous. To try the same setting locally, compare these sequential runs using the same verified ARM64 image:

```sh
export LOAD_TEST_IMAGE=sha256:ca38d256c70e037d76b40877a2d697470807bc1a880566d3a6b8e3acd06b57af
env -u LOAD_TEST_WEB_CONCURRENCY mise exec -- bin/load-test
LOAD_TEST_WEB_CONCURRENCY=2 mise exec -- bin/load-test
```

The one-process control and the two-worker run used the same local Docker host, image, 442,955-byte PNG, synthetic jobs, 12 measured iterations per user, and separate PDF phases. Each run started with fresh storage and the existing warm-up. The second worker can see fewer warm-up requests because connections are distributed across workers. The earlier Step 20 run measured 671.1 ms at 20 users, while the paired control here measured 391.2 ms. Use the paired control for the comparison.

All measured operations had **0% errors** in both runs. In the table, each cell shows **one process → two workers**.

| Users | Operation | p95 (ms) | Successful ops/s |
| ---: | --- | ---: | ---: |
| 1 | Open job | 30.4 → 30.8 | 21.62 → 22.52 |
| 1 | Save checklist | 23.9 → 20.7 | 21.62 → 22.52 |
| 1 | Upload photo | 29.2 → 35.8 | 21.62 → 22.52 |
| 1 | Handover PDF | 61.3 → 63.8 | 29.45 → 29.04 |
| 5 | Open job | 35.5 → 186.6 | 47.58 → 46.46 |
| 5 | Save checklist | 45.9 → 70.4 | 47.58 → 46.46 |
| 5 | Upload photo | 114.8 → 121.2 | 47.58 → 46.46 |
| 5 | Handover PDF | 143.7 → 94.8 | 51.92 → 72.16 |
| 10 | Open job | 89.5 → 48.6 | 57.85 → 70.26 |
| 10 | Save checklist | 86.9 → 109.1 | 57.85 → 70.26 |
| 10 | Upload photo | 132.9 → 153.0 | 57.85 → 70.26 |
| 10 | Handover PDF | 262.1 → 157.0 | 51.62 → 83.45 |
| 20 | Open job | 113.0 → 119.2 | 63.79 → 85.03 |
| 20 | Save checklist | 116.9 → 145.8 | 63.79 → 85.03 |
| 20 | Upload photo | 198.3 → 167.3 | 63.79 → 85.03 |
| 20 | Handover PDF | 391.2 → 371.0 | 55.57 → 86.09 |

At 20 users, Thruster PDF p95 fell from 384 to 363 ms while the Rails controller p95 rose from 68.9 to 88.0 ms. Two workers improved concurrent throughput without making individual renders faster. The two-worker run also used more CPU and memory. The mixed workload showed higher tail latency for some operations, including opening jobs at 5 users and checklist saves at 20. Neither run logged a SQLite busy or locked error.

Both runs verified saved checklist state and stored photo bytes for all 20 jobs. A separate two-worker production check verified `/up`, an approved coordinator PDF, a sign-in redirect for a signed-out request, and no PDF download for technicians or unapproved jobs. The Rails suite passed with 51 tests and 714 assertions.

Hosted staging was unavailable. After the Compose change is present on the staging host, use the existing digest-pinned image and recreate only the app service:

```sh
bin/staging up --detach --wait --wait-timeout 120 --no-deps app
bin/staging release
```

To return to Puma single mode, set `STAGING_WEB_CONCURRENCY=0` in the staging runtime file and repeat those commands. Both settings reuse the existing staging database and uploads.

## Production pilot

Production uses the same Rails image, Compose, and Caddy approach as staging. It has a separate Compose project, runtime file, application storage volume, and TLS volume. Caddy requires a named pilot gateway credential over HTTPS before forwarding any request. Each person also signs in with their own Rails account in the single pilot organization. Rails continues to enforce organization, role, assignment, and evidence access checks.

### Prepare the host and credentials

Before launch, identify a dedicated Docker host with Compose, a production DNS name, a registry repository the host can pull from, and an approved staging release. The host needs inbound TCP ports 80 and 443 for Caddy and persistent Docker storage. Ports 80 and 443 must be available on this host. Arrange a private backup destination and a retention schedule for the pilot.

Use `bin/staging release` on staging and record its `running_reference` after staging verification. It must be a registry reference ending in `@sha256:...`. Select a production host that can run that verified image. A different host architecture requires a matching image to be built and verified on staging first.

On the production host, prepare the private configuration **once** before launch. Replace the hostname and image reference below. Keep this file and the generated secret across releases.

```sh
umask 077
mkdir -p "$HOME/.config/solarcube"
{
  printf '%s\n' 'PRODUCTION_HOSTNAME=pilot.example.com'
  printf '%s\n' 'PRODUCTION_IMAGE=ghcr.io/YOUR_NAMESPACE/solarcube@sha256:YOUR_STAGING_VERIFIED_DIGEST'
  printf 'PRODUCTION_SECRET_KEY_BASE=%s\n' "$(openssl rand -hex 64)"
  printf 'PRODUCTION_PILOT_ACCESS_FILE=%s\n' "$HOME/.config/solarcube/pilot-access.caddy"
} > "$HOME/.config/solarcube/production.env"

docker run --rm -it caddy:2 caddy hash-password
```

Generate a unique, strong gateway password for the smoke operator. Paste only the hash into `$HOME/.config/solarcube/pilot-access.caddy` on a line like `pilot-smoke <BCRYPT_HASH>`, and set the file mode to `600`. The file is mounted read-only in Caddy. After pilot approval, add one named gateway entry per invited user and give each a separate Rails account. Caddy strips the gateway Authorization header before forwarding to Rails. When the gateway file changes, recreate only the production proxy so it reads the updated file.

```sh
chmod 600 "$HOME/.config/solarcube/pilot-access.caddy"
bin/production config --quiet
```

### Promote after launch approval

Set `approved_image` to the exact `running_reference` recorded on staging. Compare it with the configured production image before starting any production container.

```sh
approved_image='ghcr.io/YOUR_NAMESPACE/solarcube@sha256:YOUR_STAGING_VERIFIED_DIGEST'
if [ "$(bin/production config --images app)" = "$approved_image" ] &&
   bin/production pull &&
   bin/production up --detach --wait --wait-timeout 120 &&
   curl --fail --retry 12 --retry-all-errors --retry-delay 2 --user pilot-smoke https://pilot.example.com/up
then
  release=$(bin/production release)
  if [ "${release%% *}" = "running_reference=$approved_image" ]; then
    printf '%s %s\n' "$(date -u +%FT%TZ)" "$release" | tee -a "$HOME/.config/solarcube/production-releases.log"
  else
    printf '%s\n' 'The running image does not match the approved digest.' >&2
  fi
else
  printf '%s\n' 'Promotion did not pass the image or health checks. Inspect bin/production logs app proxy.' >&2
fi
```

Record both the immutable registry reference and the local image ID. The app entrypoint runs `db:prepare` on startup. The Compose service passes the production hostname through the image's existing host/TLS switch, named `SOLARCUBE_STAGING_HOST`, so promotion can reuse the exact same app image.

| Production volume | Container mount | Data |
| --- | --- | --- |
| `solarcube_production_storage` | `/rails/storage` | App, cache, queue, and cable SQLite databases and private photo uploads |
| `solarcube_production_tls` | `/data` in Caddy | TLS certificates and ACME account state |

### Pilot smoke check

After launch approval, bootstrap one pilot organization and two designated smoke accounts. Replace the organization name before running. Enter separate Rails passwords at the hidden prompts. The command expects a fresh production database.

```sh
bin/production exec app bin/rails runner '
  require "io/console"
  abort "Expected a fresh production database" unless Rails.env.production? && Organization.none? && User.none?
  terminal = IO.console or abort "Run in a terminal"
  coordinator_password = terminal.getpass("Smoke coordinator password: ")
  technician_password = terminal.getpass("Smoke technician password: ")
  Organization.transaction do
    organization = Organization.create!(name: "<PILOT_INSTALLER_NAME>")
    organization.users.create!(email_address: "coordinator@pilot-smoke.example", role: :coordinator, password: coordinator_password)
    organization.users.create!(email_address: "technician@pilot-smoke.example", role: :technician, password: technician_password)
  end
'
```

1. Open the HTTPS site without the gateway credential and confirm it returns **401**. Enter the gateway credential and sign in as the smoke coordinator.
2. Create a designated job named **Production Pilot Smoke Test** with a synthetic address. Add a checklist item and assign the smoke technician. For repeated runs, add a timestamp to the smoke job name.
3. In a separate browser session, sign in as the smoke technician. Complete the item and reload the page to verify it stayed complete. Upload a synthetic PNG or JPEG and verify the photo still opens after reload.
4. Submit for review. As the coordinator, approve the job, download the handover PDF, and open it. Confirm the report contains the test job and its evidence photo.
5. In the browser Network panel, copy the upload and PDF requests’ `X-Request-ID` headers. Check that both success events and the promoted `release_digest` appear in Rails stdout. Use the pilot gateway credential for external health probes to `/up`.
6. During a short maintenance window, take a backup. Verify the archive lists the SQLite databases and the smoke photo, then confirm HTTPS `/up` succeeds again.

```sh
request_id=PASTE_REQUEST_ID
bin/production logs --since 30m --no-color app | grep -F "\"request_id\":\"$request_id\""

umask 077
mkdir -p "$HOME/.local/share/solarcube/production-backups"
archive="$HOME/.local/share/solarcube/production-backups/storage-$(date -u +%Y%m%dT%H%M%SZ).tar.gz"
bin/production backup "$archive"
tar -tzf "$archive"
curl --fail --retry 12 --retry-all-errors --retry-delay 2 --user pilot-smoke https://pilot.example.com/up
```

Copy production backups to the private off-host destination. Use the separate disposable restore procedure above with a compatible production image. Keep production data and archives out of staging.

### Roll back a pilot release

Record the running reference and take a production backup before every update. If an update fails, choose a previous digest from the production release log that can still read and write the current schema. Set `PRODUCTION_IMAGE` to that reference in the production runtime file:

```sh
bin/production pull app
bin/production up --detach --wait --wait-timeout 120 --no-deps app
curl --fail --user pilot-smoke https://pilot.example.com/up
bin/production release
```

Confirm the running reference matches the previous digest and repeat a checklist write and photo retrieval on the smoke job. A rollback changes the app container and keeps both persistent volumes. It does not reverse a SQLite migration. Use the rehearsal and restore process for an incompatible schema before making any production data changes.

The pilot configuration was rehearsed in a disposable loopback-only stack using the locally verified ARM64 image from Step 21. The HTTPS gateway blocked unauthenticated requests, and the browser smoke check passed through PDF download. Rails stdout contained both the upload and PDF events. An offline volume backup contained the synthetic job database and uploaded photo, and HTTPS health recovered after restart. Public DNS, certificate issuance, registry promotion, and pilot onboarding still need the approved production host and launch authorization.

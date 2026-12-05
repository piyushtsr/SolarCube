# First DigitalOcean staging deployment

This uses the existing Rails image, Docker Compose, and Caddy on one Droplet. SQLite and private Active Storage Disk uploads share a named Docker volume. Use synthetic data only. The staging site exposes the Rails sign-in page over HTTPS and has no public registration.

1. **DigitalOcean dashboard — Create the staging Droplet.** Choose the Docker Marketplace image, attach your SSH public key, and record the public IPv4 address. A Basic 2 GiB Droplet is a starting point for the smoke check. Allow inbound TCP 22 from your admin IP and TCP 80 and 443 from the internet. No Rails port needs a public firewall rule. Create or select a private DigitalOcean Container Registry and record its name. The Droplet is billable. The registry can use Starter if the image fits its quota, otherwise choose a paid tier. An existing domain is enough. Managed PostgreSQL, Spaces, and a separate disk are unnecessary for this milestone. [Docker Marketplace image](https://marketplace.digitalocean.com/apps/docker) · [Droplet pricing](https://www.digitalocean.com/pricing/droplets) · [Registry pricing](https://docs.digitalocean.com/products/container-registry/details/pricing/)

2. **DNS provider — Point the staging name at the Droplet.** Create an A record such as `staging.example.com → DROPLET_IPV4`. Use a hostname in a domain you control. Keep it DNS-only for initial certificate issuance if your provider offers proxying. Add an AAAA record only if you configured working IPv6 on the Droplet. Caddy will use the hostname and reachable ports 80/443 to obtain the certificate. [Caddy automatic HTTPS](https://caddyserver.com/docs/automatic-https)

3. **Droplet over SSH — Check Docker and the CPU architecture.** Connect from your Mac using `ssh root@DROPLET_IPV4`, or use your configured admin account with Docker access. The architecture determines the image you build.

   ```sh
   docker version --format '{{.Server.Os}}/{{.Server.Arch}}'
   docker compose version
   ```

   If the Compose plugin is missing, install it using Docker's instructions for the Droplet's OS before continuing. [Docker Compose plugin](https://docs.docker.com/compose/install/linux/)

4. **My Mac — Build, boot, and publish the same image.** From SolarCube, with Docker Desktop running, install `doctl` with `brew install doctl` if needed. If you have no authenticated context for the correct team, run `doctl auth init --context solarcube-staging` and enter an API token that can create registry push credentials at the prompt. Set `platform` to the Droplet's output from step 3. The existing release check runs Rails tests, builds the image for that platform, and boots it with isolated storage.

   ```sh
   platform=linux/amd64
   registry=YOUR_REGISTRY_NAME
   repository="registry.digitalocean.com/$registry/solarcube"
   RELEASE_PLATFORM="$platform" mise exec -- bin/release-check
   ```

   Continue after the release check passes. Copy its **Booted local image ID**. Use a new release tag each time and copy the top-level registry **Digest** printed by the final command. The resulting `STAGING_IMAGE` is the repository followed by `@sha256:...`.

   ```sh
   image_id=sha256:YOUR_BOOTED_LOCAL_IMAGE_ID
   release_ref="$repository:staging-$(date -u +%Y%m%dT%H%M%SZ)"
   doctl registries login "$registry" &&
     docker tag "$image_id" "$release_ref" &&
     docker push "$release_ref" &&
     docker buildx imagetools inspect "$release_ref"
   ```

   [doctl setup](https://docs.digitalocean.com/reference/doctl/how-to/install/) · [DOCR push quickstart](https://docs.digitalocean.com/products/container-registry/getting-started/quickstart/)

5. **My Mac — Send the deployment files and pull-only credentials.** This transfers only the staging Compose files and wrappers, so a remote checkout and a copy of your local database are unnecessary. Change `ssh_target` if you use a different admin account. Keep the read-only Docker config in its own directory on the Droplet. Renew those credentials before they expire.

   ```sh
   ssh_target=root@DROPLET_IPV4
   ssh "$ssh_target" 'umask 077; mkdir -p "$HOME/solarcube-staging" "$HOME/.config/solarcube/registry"'
   tar -cf - config/staging bin/staging bin/deploy-target bin/deployment-storage-backup |
     ssh "$ssh_target" 'tar -xf - -C "$HOME/solarcube-staging"'
   doctl registries docker-config "$registry" --expiry-seconds 2592000 |
     ssh "$ssh_target" 'umask 077; cat > "$HOME/.config/solarcube/registry/config.json"'
   ```

   [DOCR read-only Docker configuration](https://docs.digitalocean.com/reference/doctl/reference/registries/docker-config/)

6. **Droplet over SSH — Set the runtime values and start the stack.** Set the real DNS hostname and the published registry reference. `STAGING_SECRET_KEY_BASE` is the only Rails secret required by this Compose file. Generate it once on the Droplet and retain it across releases. The registry pull credential is separate. The image entrypoint prepares the SQLite databases on the volume before booting Rails.

   ```sh
   cd "$HOME/solarcube-staging"
   export DOCKER_CONFIG="$HOME/.config/solarcube/registry"
   hostname=staging.example.com
   image='registry.digitalocean.com/YOUR_REGISTRY_NAME/solarcube@sha256:YOUR_REGISTRY_DIGEST'
   umask 077
   (
     set -C
     {
       printf 'STAGING_HOSTNAME=%s\n' "$hostname"
       printf 'STAGING_IMAGE=%s\n' "$image"
       printf 'STAGING_SECRET_KEY_BASE=%s\n' "$(openssl rand -hex 64)"
     } > "$HOME/.config/solarcube/staging.env"
   )
   ```

   This refuses to overwrite an existing runtime file. On subsequent SSH sessions, export `DOCKER_CONFIG` again before pulling or replacing the app. Continue after the file is ready:

   ```sh
   bin/staging config --quiet &&
     bin/staging pull &&
     bin/staging up --detach --wait --wait-timeout 120 &&
     curl --fail --retry 12 --retry-all-errors --retry-delay 2 "https://$hostname/up" &&
     bin/staging release
   ```

   If health or certificate issuance fails, run `bin/staging logs --tail 100 app proxy`. To identify the storage volume from the running container:

   ```sh
   container_id=$(bin/staging ps --quiet app)
   docker inspect --format '{{range .Mounts}}{{if eq .Destination "/rails/storage"}}{{.Name}} -> {{.Destination}}{{end}}{{end}}' "$container_id"
   ```

   Expected output is `solarcube_staging_storage -> /rails/storage`. This volume contains `production.sqlite3`, the auxiliary SQLite databases, and private photo files. Caddy's certificate state lives separately in `solarcube_staging_tls`.

7. **Droplet over SSH — Create staging-only users once.** This uses a fresh staging database. Set separate passwords at the prompts and keep them private.

   ```sh
   bin/staging exec app bin/rails runner '
     require "io/console"
     abort "Expected fresh staging" unless ENV["SOLARCUBE_STAGING_HOST"].present? && Organization.none? && User.none?
     terminal = IO.console or abort "Run in a terminal"
     coordinator_password = terminal.getpass("Staging coordinator password: ")
     technician_password = terminal.getpass("Staging technician password: ")
     Organization.transaction do
       organization = Organization.create!(name: "Staging Demo Installer")
       organization.users.create!(email_address: "coordinator@staging.example", role: :coordinator, password: coordinator_password)
       organization.users.create!(email_address: "technician@staging.example", role: :technician, password: technician_password)
     end
   '
   ```

8. **My Mac — Create the smoke job and view the photo.** Open `https://YOUR_STAGING_HOSTNAME`, sign in as the coordinator, and create an in-progress job with a synthetic name and address. Assign the staging technician and upload a test JPEG or PNG up to 10 MB. Open the photo from the job detail. In a separate browser session, sign in as the assigned technician and confirm the job and photo are visible. Keep the job URL for the last check.

9. **Droplet over SSH — Replace Rails and check its storage mount.** Recreate only the app service. The container ID should change, the image reference should remain pinned to the same digest, and the same named volume should still be mounted.

   ```sh
   before=$(bin/staging ps --quiet app)
   bin/staging up --detach --wait --wait-timeout 120 --no-deps --force-recreate app
   after=$(bin/staging ps --quiet app)
   test -n "$before" && test -n "$after" && test "$before" != "$after"
   docker inspect --format '{{range .Mounts}}{{if eq .Destination "/rails/storage"}}{{.Name}} -> {{.Destination}}{{end}}{{end}}' "$after"
   bin/staging release
   curl --fail "https://$hostname/up"
   ```

10. **My Mac — Confirm persistence.** Reload the saved HTTPS job URL as the authorized technician and open the same photo. A healthy `/up` verifies the app boots. Reopening the job and photo verifies the database, attachment metadata, and file survived replacement.

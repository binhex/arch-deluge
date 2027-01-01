# Application

[Deluge](http://deluge-torrent.org/)

## Description

Deluge is a full-featured ​BitTorrent client for Linux, OS X, Unix and Windows.
It uses ​libtorrent in its backend and features multiple user-interfaces
including: GTK+, web and console. It has been designed using the client server
model with a daemon process that handles all the bittorrent activity. The Deluge
daemon is able to run on headless machines with the user-interfaces being able
to connect remotely from any platform.

## Build notes

Latest stable Deluge release from Arch Linux repo.

## Usage

```bash
docker run -d \
    -p 8112:8112 \
    -p 58846:58846 \
    -p 58946:58946 \
    --name=<container name> \
    -v <path for data files>:/data \
    -v <path for config files>:/config \
    -v /etc/localtime:/etc/localtime:ro \
    -e GLUETUN_INCOMING_PORT=<yes|no> \
    -e GLUETUN_CONTROL_SERVER_PORT=<port> \
    -e GLUETUN_CONTROL_SERVER_USERNAME=<username> \
    -e GLUETUN_CONTROL_SERVER_PASSWORD=<password> \
    -e WEBUI_PORT=<port> \
    -e ENABLE_WEBUI_AUTOCONNECT=<yes|no> \
    -e ENABLE_WEBUI_PASSWORD=<yes|no> \
    -e DELUGE_DAEMON_LOG_LEVEL=<critical|error|warning|info|debug> \
    -e DELUGE_WEB_LOG_LEVEL=<critical|error|warning|info|debug> \
    -e ENABLE_STARTUP_SCRIPTS=<yes|no> \
    -e STARTUP_SCRIPTS_MODE=<wait|parallel> \
    -e HEALTHCHECK_COMMAND=<command> \
    -e HEALTHCHECK_ACTION=<action> \
    -e HEALTHCHECK_HOSTNAME=<hostname> \
    -e UMASK=<umask for created files> \
    -e PUID=<uid for user> \
    -e PGID=<gid for user> \
    binhex/arch-deluge
```

Please replace all user variables in the above command defined by <> with the
correct values.

## Access application

`http://<host ip>:8112`

## Example

```bash
docker run -d \
    -p 8112:8112 \
    -p 58846:58846 \
    -p 58946:58946 \
    --name=deluge \
    -v /apps/docker/deluge/data:/data \
    -v /apps/docker/deluge/config:/config \
    -v /etc/localtime:/etc/localtime:ro \
    -e GLUETUN_INCOMING_PORT=no \
    -e WEBUI_PORT=8112 \
    -e DELUGE_DAEMON_LOG_LEVEL=info \
    -e DELUGE_WEB_LOG_LEVEL=info \
    -e ENABLE_STARTUP_SCRIPTS=no \
    -e STARTUP_SCRIPTS_MODE=wait \
    -e UMASK=000 \
    -e PUID=0 \
    -e PGID=0 \
    binhex/arch-deluge
```

## Notes

`ENABLE_STARTUP_SCRIPTS` when set to `yes` (default `no`) will allow a user to
install additional packages from the official Arch Repository or the Arch User
Repository (AUR) via scripts located in the folder `/config/deluge/scripts/`.

`STARTUP_SCRIPTS_MODE` controls how those scripts are executed, set to `wait`
(default) to run each script in turn and wait for it to complete before the next
script runs, or `parallel` to run all scripts at the same time.

`ENABLE_WEBUI_AUTOCONNECT` when set to `no` (default `yes`) stops the container from provisioning the
Deluge Web UI's default daemon. With the default, the Web UI connects to the daemon inside this
container by itself after a restart, so it no longer stops on the connection manager; a valid
default daemon you set yourself is never overwritten.

`ENABLE_WEBUI_PASSWORD` when set to `no` (default `yes`) disables the Deluge Web UI
Login prompt so the Web UI opens directly as an admin user. Anyone who can reach the Web UI port
then has admin access without a password - only use this when access is restricted by a reverse
proxy or firewall. The stored Web UI password is left untouched and works again when the variable
is set back to `yes`.

User ID (PUID) and Group ID (PGID) can be found by issuing the following command
for the user you want to run the container as:-

```bash
id <username>
```

Default password for the webui is "deluge"
___
If you appreciate my work, then please consider buying me a beer  :D

[![PayPal donation](https://www.paypal.com/en_US/i/btn/btn_donate_SM.gif)](https://www.paypal.com/cgi-bin/webscr?cmd=_s-xclick&hosted_button_id=MM5E27UX6AUU4)

[Documentation](https://github.com/binhex/documentation) | [Support forum](http://forums.unraid.net/index.php?topic=45820.0)

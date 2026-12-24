FROM ghcr.io/docker-mailserver/docker-mailserver:17.0.0@sha256:38b84af8852c578a9a1cc8a5fbd5f2c9b6caddfac7048d0c2b46b4d2f5b122b7

# Cron sends no reports by mail. The configuration does not change at runtime, so nothing watches it.
# Stopping: the log and Valkey go last, their clients wait for them. Rspamd does not stop while it
# compiles its rules after an update, so it is killed soon.
RUN groupadd -g 6000 guard && useradd -u 6000 -g guard -d /nonexistent -s /usr/sbin/nologin guard \
    && crontab -r && sed -i '1i MAILTO=""' /etc/crontab \
    && ln -sf /bin/true /usr/local/bin/check-for-changes.sh \
    && sed -i -e '/^\[program:rsyslog\]/a priority=1' -e '/^\[program:rspamd-valkey\]/a priority=2' \
        -e '/^\[program:rspamd\]/,/^command/s/^stopwaitsecs=.*/stopwaitsecs=5/' \
        /etc/supervisor/conf.d/dms-services.conf

# docker-mailserver switches. Everything here is fixed; the runtime settings are in README.md.
ENV OVERRIDE_HOSTNAME=mail.uye.rocks \
    POSTMASTER_ADDRESS=postmaster@uye.rocks \
    ENABLE_RSPAMD=1 \
    RSPAMD_LEARN=1 \
    ENABLE_AMAVIS=0 \
    ENABLE_CLAMAV=0 \
    ENABLE_FAIL2BAN=0 \
    ENABLE_MANAGESIEVE=0 \
    ENABLE_OPENDKIM=0 \
    ENABLE_OPENDMARC=0 \
    ENABLE_POLICYD_SPF=0 \
    ENABLE_POP3=0 \
    ENABLE_QUOTAS=0 \
    ENABLE_SPAMASSASSIN=0 \
    ENABLE_UPDATE_CHECK=0 \
    PERMIT_DOCKER=none \
    POSTFIX_INET_PROTOCOLS=ipv4 \
    DOVECOT_INET_PROTOCOLS=ipv4 \
    POSTFIX_MESSAGE_SIZE_LIMIT=26214400 \
    LOGROTATE_INTERVAL=daily \
    LOGROTATE_COUNT=1 \
    SSL_TYPE=manual \
    SSL_KEY_PATH=/var/mail-state/tls/key.pem \
    SSL_CERT_PATH=/var/mail-state/tls/cert.pem

# docker-mailserver merges dms/ into its own configuration at the first start.
COPY dms/ /tmp/docker-mailserver/
COPY rspamd/ /etc/rspamd/local.d/
COPY postfix/ /usr/share/uye-mail/
COPY --chmod=0555 bin/mail-server /usr/local/bin/mail-server

EXPOSE 25 9154 10465 10993
HEALTHCHECK --interval=30s --timeout=5s --start-period=120s --start-interval=2s --retries=3 \
    CMD ["/usr/local/bin/mail-server", "healthcheck"]
ENTRYPOINT ["/usr/local/bin/mail-server"]
CMD ["run"]

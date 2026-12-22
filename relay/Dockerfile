FROM docker.io/library/alpine:3.24@sha256:f59abe656b692d901e184be3445e084786602108599d2a51d229c0f5a48c71bf

# Fixed IDs: files in the queue volume keep their owner when Alpine renumbers system users.
RUN addgroup -S -g 101 postfix && addgroup -S -g 102 postdrop && addgroup -S -g 103 guard \
    && adduser -S -D -H -h /var/lib/uye-mail -s /sbin/nologin -u 101 -G postfix postfix \
    && adduser -S -D -H -h /var/lib/uye-mail -s /sbin/nologin -u 103 -G guard guard \
    && apk add --no-cache ca-certificates-bundle cyrus-sasl-login postfix postfix-pcre python3

COPY postfix/ /usr/share/uye-mail/
COPY --chmod=0555 bin/relay /usr/local/bin/relay

# A new volume at /var/lib/uye-mail starts as a copy of this directory with its owners.
# /etc/postfix is written at start, so it lives on the /run tmpfs.
RUN install -d -m 0755 /var/lib/uye-mail \
    && mv /var/spool/postfix /var/lib/uye-mail/queue \
    && install -d -m 0700 -o postfix -g postfix /var/lib/uye-mail/data \
    && install -d -m 0700 -o guard -g guard /var/lib/uye-mail/guard \
    && cp -R /etc/postfix/dynamicmaps.cf /etc/postfix/dynamicmaps.cf.d /etc/postfix/postfix-files \
        /etc/postfix/postfix-files.d /usr/share/uye-mail/ \
    && rm -rf /etc/postfix && ln -s /run/postfix /etc/postfix

EXPOSE 25 9154
HEALTHCHECK --interval=30s --timeout=5s --start-period=30s --start-interval=2s --retries=3 \
    CMD ["/usr/local/bin/relay", "healthcheck"]
ENTRYPOINT ["/usr/local/bin/relay"]
CMD ["run"]

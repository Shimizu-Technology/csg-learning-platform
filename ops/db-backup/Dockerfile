FROM postgres:17.12-alpine3.23

RUN apk add --no-cache \
    age=1.2.1-r15 \
    aws-cli=2.32.7-r0 \
    bash=5.3.3-r1 \
    curl=8.23.0-r0 \
    jq=1.8.2-r0

COPY backup.sh /usr/local/bin/backup.sh
USER postgres
ENTRYPOINT ["/usr/local/bin/backup.sh"]
CMD []

FROM alpine@sha256:4bcff63911fcb4448bd4fdacec207030997caf25e9bea4045fa6c8c44de311d1
RUN apk add --no-cache chromium && adduser -D browser
USER browser
ENV HOME=/home/browser
WORKDIR /home/browser
ENTRYPOINT ["chromium", "--headless", "--disable-gpu", "--dump-dom"]
CMD ["data:text/html,<title>Firecracker Chromium</title><p>FC-CHROMIUM-OK</p>"]

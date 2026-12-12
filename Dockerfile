FROM domainelibre/yunohost:latest

COPY start.sh /start.sh
COPY patch-catalog.sh /patch-catalog.sh
RUN chmod +x /start.sh /patch-catalog.sh && /patch-catalog.sh

EXPOSE 10000

CMD ["/start.sh"]

FROM busybox:1.38@sha256:850f8d5ddea5167d5818f023fbbf809d9dcffc9d3c844e597e26b27b401ab7d5 AS release

# renovate: both lines are updated by the custom manager in renovate.json
ARG GROCY_VERSION=4.8.1
ARG GROCY_SHA256=5fa8724ae2441f327c319c9b21ff2e583f09d9458f77f44cc78ff980d6e938e0

ADD --checksum=sha256:${GROCY_SHA256} https://github.com/grocy/grocy/releases/download/v${GROCY_VERSION}/grocy_${GROCY_VERSION}.zip /grocy.zip
# The zip carries no Unix modes, so busybox leaves the folders writable for everyone.
RUN unzip -q /grocy.zip -d /app && chmod -R u=rwX,go=rX /app

FROM mlocati/php-extension-installer:2.13.4@sha256:584fcc217b94a10187367552f6571cd8680ee4bf22bd752f1087a7d55e35e7de AS extensions

# PHP stays on the minor that grocy pins in its composer.json. SQLite is Debian's 3.46 on
# purpose: grocy's recipe and meal plan pages time out on 3.53 and newer.
FROM php:8.5-apache-trixie@sha256:482f5e761acf3dae9115046094165205ec33f6492de9d0f1fc714a634f2b2d5e

COPY --from=extensions /usr/bin/install-php-extensions /usr/local/bin/
# /data is open to everyone because a new volume takes over its mode and any uid has to write there.
RUN apt-get update \
	&& apt-get upgrade -y \
	&& install-php-extensions exif gd intl ldap \
	&& rm -rf /var/lib/apt/lists/* \
	&& a2enmod rewrite \
	&& sed -i 's/^Listen 80$/Listen 8080/' /etc/apache2/ports.conf \
	&& mv "$PHP_INI_DIR/php.ini-production" "$PHP_INI_DIR/php.ini" \
	&& install -d -m 777 /data

COPY --from=release /app /app
COPY rootfs /

# /tmp is the only writable path besides /data when the root filesystem is read-only.
ENV GROCY_DATAPATH=/data \
	APACHE_RUN_DIR=/tmp/apache2 \
	APACHE_LOCK_DIR=/tmp/apache2 \
	APACHE_PID_FILE=/tmp/apache2/apache2.pid

WORKDIR /app
# By number, so that Kubernetes can check runAsNonRoot. This is www-data.
USER 33
VOLUME /data
EXPOSE 8080

HEALTHCHECK --start-period=2m CMD ["check-grocy"]

CMD ["start-grocy"]

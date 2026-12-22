# Contributing to docker-grocy

Thank you for your interest in contributing!

## Development Setup

You need Docker with Buildx, and Bash for the tests.

```bash
git clone https://github.com/itsh-cloud/docker-grocy.git
cd docker-grocy
docker build -t grocy:dev .
```

## Running Tests

```bash
tests/run.sh grocy:dev                                          # behaviour of the image
tests/upgrade.sh ghcr.io/itsh-cloud/grocy:latest grocy:dev      # upgrade with existing data
shellcheck -S warning tests/*.sh rootfs/usr/local/bin/*
```

Set `DOCKER` to use another command, for example `DOCKER=podman`.

## Updates

Renovate opens a pull request for every new version of grocy, the base images and the actions, and merges it when the `ci` check is green. New versions wait three days first. Major versions wait for a person.

PHP stays on the minor version that grocy pins in its `composer.json`. When grocy moves on, change the PHP tag in the `Dockerfile` in the same pull request as the grocy version.

## Pull Request Process

1. Fork the repository and create a feature branch from `main`.
2. Ensure all tests pass. A change in behaviour comes with a test in `tests/run.sh`.
3. Write a clear commit message using [Conventional Commits](https://www.conventionalcommits.org/) (`feat:`, `fix:`, `chore:`, etc.).
4. Open a PR against `main` with a description of what and why.
5. Address review feedback.

## Reporting Issues

Open an issue on GitHub with:
- What you expected to happen
- What actually happened
- Steps to reproduce
- Image tag, and the output of `docker logs` for the container

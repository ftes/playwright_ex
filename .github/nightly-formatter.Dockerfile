FROM hexpm/elixir:1.20.5-erlang-29.1.2-debian-trixie-20261123@sha256:55444e2f93190eb1d236a694cc4c33199e7414551a441fd771ed4985c9eb5c21

WORKDIR /app
ENV MIX_ENV=test
COPY .formatter.exs mix.exs mix.lock ./
COPY config/ config/
RUN printf 'nil\n' | mix format --stdin-filename lib/example.ex -

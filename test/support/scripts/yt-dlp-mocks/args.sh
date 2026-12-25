#!/bin/bash

for arg in "$@"; do
  printf '%s\0' "$arg"
done

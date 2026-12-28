The GPU of `anuramat-bgm5` is a Radeon 8060S (gfx1151, RDNA 3.5) that
shares its RAM with the CPU. PyTorch from nixpkgs runs on it, built
with `config.rocmSupport = true`; AMD's pip wheels don't, on NixOS.
Some operations fail, or silently return wrong numbers, depending on
the versions: below, "old" is a nixpkgs of 2026-03 (torch 2.10), and
"new" one of 2026-10 (torch 2.15, the `nixpkgs-unstable-slow` of
`/etc/nixos`), both on HIP 7.2; the dates are of the last check.

You MUST compare the output of a new model, or of a new operation in
an existing one, with the CPU's before you trust it.

- Matrix-vector products (`A @ v`) of 2^24 rows and more: wrong
  numbers, or `HIPBLAS_STATUS_INTERNAL_ERROR` at exactly 2^24 (old and
  new, 2026-12-28). Split them into chunks of fewer rows.
- `scaled_dot_product_attention` in float32: fine on old, garbage on
  torch 2.13 (2026-11-25), `operation not supported` on new
  (2026-12-28). float16 and bfloat16 are right, and so is float32
  under `sdpa_kernel(SDPBackend.MATH)`.
- BatchNorm: `no such column: mode` and `miopenStatusInternalError` on
  old, also with an empty MIOpen database; fixed in new (2026-12-28).
  On old, use GroupNorm.
- Convolutions fail with `hip runtime failed to load` and `Please
  provide architecture` on old (2026-12-28), unless
  `${rocmPackages.clr}/lib` is in `LD_LIBRARY_PATH`; new doesn't need
  it.
- Double backward, e.g. an exact Jacobian-vector product (old,
  2026-08): convolutions are about 20 times slower than forward, and
  the fused GroupNorm returns NaN for some inputs. Use finite
  differences, or replace `F.group_norm` with elementary operations.
- float64 convolutions: about 10 times slower than float32, as MIOpen
  has no kernels for them (old, 2026-06).
- ONNX Runtime's MIGraphX provider doesn't work (1.27.1, 2026-11-29):
  run ONNX models on the CPU.

MIOpen compiles a kernel for every new configuration of a convolution,
the batch size included, on its first use, which can take minutes:

- Keep the shapes constant, e.g. compute the full batch and mask the
  results instead of shrinking the batch.
- The kernels are cached in `~/.config/miopen` and `~/.cache/miopen`,
  or in `MIOPEN_USER_DB_PATH` and `MIOPEN_CUSTOM_CACHE_DIR`. In the
  sandbox, only the first of them persists, so set the second variable
  to a gitignored directory in the repo.
- The search for the kernel of a convolution's backward pass can hang
  the GPU (old, 2026-12-18): Linux then resets it, which kills
  every process that uses it, other sessions' and `llama-server`
  included. You MUST set `MIOPEN_FIND_MODE=FAST` for whatever
  backpropagates through convolutions, and SHOULD replace a patch
  embedding (kernel size = stride) with `unfold` and a matrix product.

Run one GPU process at a time: concurrent ones have failed at random.
`torch.cuda.is_available()` is true in the sandbox, so a script that is
meant for the CPU may take the GPU: run it with `HIP_VISIBLE_DEVICES=`.

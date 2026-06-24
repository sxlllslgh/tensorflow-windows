/* Copyright 2015 The TensorFlow Authors. All Rights Reserved.

Licensed under the Apache License, Version 2.0 (the "License");
you may not use this file except in compliance with the License.
You may obtain a copy of the License at

    http://www.apache.org/licenses/LICENSE-2.0

Unless required by applicable law or agreed to in writing, software
distributed under the License is distributed on an "AS IS" BASIS,
WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
See the License for the specific language governing permissions and
limitations under the License.
==============================================================================*/

#if GOOGLE_CUDA

#define EIGEN_USE_GPU

#include "tensorflow/core/kernels/reduction_gpu_kernels.cu.h"

namespace tensorflow {
namespace functor {

typedef Eigen::GpuDevice GPUDevice;
typedef TTypes<float>::Tensor::Index Index;

__device__ complex128 AddComplex128Mean2D(complex128 lhs, complex128 rhs) {
  cuDoubleComplex result =
      cuCadd(make_cuDoubleComplex(lhs.real(), lhs.imag()),
             make_cuDoubleComplex(rhs.real(), rhs.imag()));
  return complex128(result.x, result.y);
}

__global__ void MeanComplex128Reduce2DKernel(const complex128* in,
                                             complex128* out, int extent_x,
                                             int extent_y, int axis,
                                             int out_size) {
  GPU_1D_KERNEL_LOOP(index, out_size) {
    complex128 sum(0);
    int divisor = extent_y;
    if (axis == 0) {
      divisor = extent_x;
      for (int x = 0; x < extent_x; ++x) {
        sum = AddComplex128Mean2D(sum, in[x * extent_y + index]);
      }
    } else {
      for (int y = 0; y < extent_y; ++y) {
        sum = AddComplex128Mean2D(sum, in[index * extent_y + y]);
      }
    }
    DividesBy<complex128> div_op(static_cast<complex128>(divisor));
    out[index] = div_op(sum);
  }
}

template <>
template <>
void ReduceFunctor<GPUDevice, functor::MeanReducer<complex128>>::Reduce<
    TTypes<complex128, 1>::Tensor, TTypes<complex128, 2>::ConstTensor,
    Eigen::array<Index, 1>>(OpKernelContext* ctx,
                            TTypes<complex128, 1>::Tensor out,
                            TTypes<complex128, 2>::ConstTensor in,
                            const Eigen::array<Index, 1>& reduction_axes,
                            const functor::MeanReducer<complex128>& reducer) {
  OP_REQUIRES(ctx, reduction_axes[0] == 0 || reduction_axes[0] == 1,
              errors::Internal("Invalid complex128 2D mean reduction axis"));
  const gpuStream_t& cu_stream = GetGpuStream(ctx);
  GpuLaunchConfig config =
      GetGpuLaunchConfig(out.size(), ctx->eigen_device<GPUDevice>());
  OP_REQUIRES_OK(ctx, GpuLaunchKernel(
                          MeanComplex128Reduce2DKernel, config.block_count,
                          config.thread_per_block, 0, cu_stream, in.data(),
                          static_cast<complex128*>(out.data()),
                          in.dimension(0), in.dimension(1), reduction_axes[0],
                          out.size()));
}

}  // end namespace functor
}  // end namespace tensorflow

#endif  // GOOGLE_CUDA

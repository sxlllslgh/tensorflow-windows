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

__device__ complex128 AddComplex128Mean3DXZ(complex128 lhs, complex128 rhs) {
  cuDoubleComplex result =
      cuCadd(make_cuDoubleComplex(lhs.real(), lhs.imag()),
             make_cuDoubleComplex(rhs.real(), rhs.imag()));
  return complex128(result.x, result.y);
}

__global__ void MeanComplex128Reduce3DXZKernel(const complex128* in,
                                               complex128* out, int extent_x,
                                               int extent_y, int extent_z) {
  GPU_1D_KERNEL_LOOP(y, extent_y) {
    complex128 sum(0);
    for (int x = 0; x < extent_x; ++x) {
      for (int z = 0; z < extent_z; ++z) {
        sum = AddComplex128Mean3DXZ(
            sum, in[(x * extent_y + y) * extent_z + z]);
      }
    }
    DividesBy<complex128> div_op(
        static_cast<complex128>(extent_x * extent_z));
    out[y] = div_op(sum);
  }
}

template <>
template <>
void ReduceFunctor<GPUDevice, functor::MeanReducer<complex128>>::Reduce<
    TTypes<complex128, 1>::Tensor, TTypes<complex128, 3>::ConstTensor,
    Eigen::array<Index, 2>>(OpKernelContext* ctx,
                            TTypes<complex128, 1>::Tensor out,
                            TTypes<complex128, 3>::ConstTensor in,
                            const Eigen::array<Index, 2>& reduction_axes,
                            const functor::MeanReducer<complex128>& reducer) {
  const gpuStream_t& cu_stream = GetGpuStream(ctx);
  GpuLaunchConfig config =
      GetGpuLaunchConfig(out.size(), ctx->eigen_device<GPUDevice>());
  OP_REQUIRES_OK(ctx,
                 GpuLaunchKernel(MeanComplex128Reduce3DXZKernel,
                                 config.block_count, config.thread_per_block,
                                 0, cu_stream, in.data(),
                                 static_cast<complex128*>(out.data()),
                                 in.dimension(0), in.dimension(1),
                                 in.dimension(2)));
}

}  // end namespace functor
}  // end namespace tensorflow

#endif  // GOOGLE_CUDA

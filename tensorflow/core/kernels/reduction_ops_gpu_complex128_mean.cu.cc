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

__global__ void DivideComplex128Mean1DKernel(complex128* out, int divisor) {
  *out = DividesBy<complex128>(static_cast<complex128>(divisor))(*out);
}

template <>
template <>
void ReduceFunctor<GPUDevice, functor::MeanReducer<complex128>>::Reduce<
    TTypes<complex128, 0>::Tensor, TTypes<complex128, 1>::ConstTensor,
    Eigen::array<Index, 1>>(OpKernelContext* ctx,
                            TTypes<complex128, 0>::Tensor out,
                            TTypes<complex128, 1>::ConstTensor in,
                            const Eigen::array<Index, 1>& reduction_axes,
                            const functor::MeanReducer<complex128>& reducer) {
  const gpuStream_t& cu_stream = GetGpuStream(ctx);
  LaunchScalarReduction(ctx, static_cast<complex128*>(out.data()),
                        static_cast<complex128*>(
                            const_cast<complex128*>(in.data())),
                        in.size(), Sum<complex128>(), complex128(0),
                        cu_stream);
  TF_CHECK_OK(GpuLaunchKernel(DivideComplex128Mean1DKernel, 1, 1, 0,
                              cu_stream,
                              static_cast<complex128*>(out.data()),
                              in.size()));
}

#define DEFINE(T, REDUCER, IN_DIMS, NUM_AXES)                          \
  template void ReduceFunctor<GPUDevice, REDUCER>::Reduce(             \
      OpKernelContext* ctx, TTypes<T, IN_DIMS - NUM_AXES>::Tensor out, \
      TTypes<T, IN_DIMS>::ConstTensor in,                              \
      const Eigen::array<Index, NUM_AXES>& reduction_axes,             \
      const REDUCER& reducer);

#define DEFINE_IDENTITY(T, REDUCER)                              \
  template void ReduceFunctor<GPUDevice, REDUCER>::FillIdentity( \
      const GPUDevice& d, TTypes<T>::Vec out, const REDUCER& reducer);

#undef DEFINE_IDENTITY
#undef DEFINE

}  // end namespace functor
}  // end namespace tensorflow

#endif  // GOOGLE_CUDA

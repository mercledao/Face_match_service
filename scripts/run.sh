# From your project's root directory
rm -rf build
# rm -rf /home/ec2-user/ckks_artifacts

mkdir build && cd build
cmake ..
make -j
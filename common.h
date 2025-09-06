#ifndef COMMON_H
#define COMMON_H

#include "troy.h"
#include <lmdb.h>

#include <random>
#include <complex>
#include <iostream>
#include <fstream>
#include <sstream>
#include <vector>
#include <string>
#include <cstring>
#include <chrono>
#include <cmath>
#include <stdexcept>
#include <algorithm>
#include <filesystem>
#include <type_traits>
#include <functional> 
#include <string_view>
#include <optional>
#include <mutex>

// =================== CONFIG ===================
static const size_t NUM_VECTORS    = 1000;
static const size_t DIM            = 512;
static const double SCALE          = (1ULL << 40);

static const std::string BASE_DIR      = "/home/ec2-user/ckks_artifacts";
static const std::string KEYS_PATH     = BASE_DIR + "/keys.bin";
static const std::string LMDB_DIR      = BASE_DIR + "/lmdb_ciphertexts";
static const std::string RESULTS_DB_PATH = BASE_DIR + "/lmdb_results";

static const size_t LMDB_MAPSIZE   = 80ULL * 1024ULL * 1024ULL * 1024ULL; // 80 GB
static const char* META_COUNT_KEY = "META:COUNT";

// =================== LMDB ERROR HANDLING (FIXED) ===================
#define MDB_CHECK(call) \
    do { \
        int mdb_rc = (call); \
        if (mdb_rc != MDB_SUCCESS) { \
            throw std::runtime_error(std::string(#call " failed: ") + mdb_strerror(mdb_rc)); \
        } \
    } while (0)

// =================== SHARED STRUCTS ===================
struct KeyBundle { troy::PublicKey pk; troy::SecretKey sk; troy::GaloisKeys gk; troy::RelinKeys rk; };

// =================== SFINAE WRAPPERS (Robust save/load) ===================
template <class T, class = void> struct has_save_stream_ctx : std::false_type {};
template <class T> struct has_save_stream_ctx<T, std::void_t<decltype(std::declval<const T&>().save(std::declval<std::ostream&>(), std::declval<troy::HeContextPointer>()))>> : std::true_type {};
template <class T, class = void> struct has_save_stream_only : std::false_type {};
template <class T> struct has_save_stream_only<T, std::void_t<decltype(std::declval<const T&>().save(std::declval<std::ostream&>()))>> : std::true_type {};
template <class T, class = void> struct has_load_stream_ctx : std::false_type {};
template <class T> struct has_load_stream_ctx<T, std::void_t<decltype(std::declval<T&>().load(std::declval<std::istream&>(), std::declval<troy::HeContextPointer>()))>> : std::true_type {};
template <class T, class = void> struct has_load_stream_only : std::false_type {};
template <class T> struct has_load_stream_only<T, std::void_t<decltype(std::declval<T&>().load(std::declval<std::istream&>()))>> : std::true_type {};

template <class Obj>
static inline void obj_save(std::ostream& os, const Obj& o, const troy::HeContextPointer& ctx) {
  if constexpr (has_save_stream_ctx<Obj>::value) o.save(os, ctx);
  else if constexpr (has_save_stream_only<Obj>::value) o.save(os);
  else { static_assert(sizeof(Obj)==0, "No compatible save(...) overload found."); }
}

template <class Obj>
static inline void obj_load(std::istream& is, Obj& o, const troy::HeContextPointer& ctx) {
  if constexpr (has_load_stream_ctx<Obj>::value) o.load(is, ctx);
  else if constexpr (has_load_stream_only<Obj>::value) o.load(is);
  else { static_assert(sizeof(Obj)==0, "No compatible load(...) overload found."); }
}

// =================== THREAD-SAFE LMDB RESULT STORE ===================
class LMDBResultStore {
public:
    explicit LMDBResultStore(const std::string& path) {
        std::filesystem::create_directories(path);
        MDB_CHECK(mdb_env_create(&env_));
        MDB_CHECK(mdb_env_set_mapsize(env_, 1024UL * 1024UL * 1024UL * 5UL)); // 5 GB
        MDB_CHECK(mdb_env_set_maxdbs(env_, 2));
        // Use MDB_NOTLS and MDB_NORDAHEAD for better thread safety and performance
        MDB_CHECK(mdb_env_open(env_, path.c_str(), MDB_NOSYNC | MDB_NOTLS | MDB_NORDAHEAD, 0664));
        
        MDB_txn *init_txn;
        MDB_CHECK(mdb_txn_begin(env_, NULL, 0, &init_txn));
        MDB_CHECK(mdb_dbi_open(init_txn, "results_db", MDB_CREATE, &dbi_));
        MDB_CHECK(mdb_txn_commit(init_txn));
        std::cout << "[ResultStore] LMDB for results initialized at " << path << std::endl;
    }

    ~LMDBResultStore() {
        if(env_){
            mdb_dbi_close(env_, dbi_);
            mdb_env_close(env_);
        }
    }

    void store(const std::string& key, const std::string& value) {
        std::lock_guard<std::mutex> lock(store_mutex_);
        
        MDB_txn *store_txn = nullptr;
        try {
            MDB_CHECK(mdb_txn_begin(env_, NULL, 0, &store_txn));
            
            MDB_val mdb_key, mdb_val;
            mdb_key.mv_size = key.size();
            mdb_key.mv_data = (void*)key.data();
            mdb_val.mv_size = value.size();
            mdb_val.mv_data = (void*)value.data();

            MDB_CHECK(mdb_put(store_txn, dbi_, &mdb_key, &mdb_val, 0));
            MDB_CHECK(mdb_txn_commit(store_txn));
            store_txn = nullptr;
            
            std::cout << "[ResultStore] Successfully stored result for key: " << key << std::endl;
        } catch (const std::exception& e) {
            if (store_txn) mdb_txn_abort(store_txn);
            std::cerr << "[ResultStore] Failed to store key " << key << ": " << e.what() << std::endl;
            throw;
        }
    }

    std::optional<std::string> get(const std::string& key) {
        std::lock_guard<std::mutex> lock(get_mutex_);
        
        MDB_txn *get_txn = nullptr;
        try {
            MDB_CHECK(mdb_txn_begin(env_, NULL, MDB_RDONLY, &get_txn));

            MDB_val mdb_key, mdb_val;
            mdb_key.mv_size = key.size();
            mdb_key.mv_data = (void*)key.data();

            int get_rc = mdb_get(get_txn, dbi_, &mdb_key, &mdb_val);
            
            if (get_rc == MDB_NOTFOUND) {
                mdb_txn_abort(get_txn);
                std::cout << "[ResultStore] Key not found: " << key << std::endl;
                return std::nullopt;
            }
            
            if (get_rc != MDB_SUCCESS) {
                mdb_txn_abort(get_txn);
                std::cerr << "[ResultStore] LMDB get error for key " << key 
                         << ": " << mdb_strerror(get_rc) << " (code: " << get_rc << ")" << std::endl;
                throw std::runtime_error("LMDB get failed: " + std::string(mdb_strerror(get_rc)));
            }

            std::string value(static_cast<char*>(mdb_val.mv_data), mdb_val.mv_size);
            mdb_txn_abort(get_txn);
            
            std::cout << "[ResultStore] Successfully retrieved result for key: " << key << std::endl;
            return value;
            
        } catch (const std::exception& e) {
            if (get_txn) mdb_txn_abort(get_txn);
            std::cerr << "[ResultStore] Exception in get() for key " << key << ": " << e.what() << std::endl;
            throw;
        }
    }

private:
    MDB_env *env_{nullptr};
    MDB_dbi dbi_{0};
    std::mutex store_mutex_;
    std::mutex get_mutex_;
};

// =================== THREAD-SAFE LMDB CIPHERTEXT STORE ===================
class LMDBCipherStore {
public:
  explicit LMDBCipherStore(const std::string& path) {
    std::filesystem::create_directories(path);
    MDB_CHECK(mdb_env_create(&env_));
    MDB_CHECK(mdb_env_set_mapsize(env_, LMDB_MAPSIZE));
    MDB_CHECK(mdb_env_open(env_, path.c_str(), MDB_NOSYNC | MDB_NOMETASYNC | MDB_NOTLS, 0664));
    
    MDB_txn* init_txn;
    MDB_CHECK(mdb_txn_begin(env_, nullptr, 0, &init_txn));
    MDB_CHECK(mdb_dbi_open(init_txn, nullptr, 0, &dbi_));
    MDB_CHECK(mdb_txn_commit(init_txn));
  }

  ~LMDBCipherStore() { 
    if(env_) { 
      mdb_dbi_close(env_, dbi_); 
      mdb_env_close(env_);
    } 
  }

  void for_each(troy::HeContextPointer context, 
                std::function<void(const std::string& key, troy::Ciphertext& value)> processor) {
      MDB_txn *iter_txn;
      MDB_cursor *cursor;
      MDB_val mdb_key, mdb_val;

      MDB_CHECK(mdb_txn_begin(env_, NULL, MDB_RDONLY, &iter_txn));
      MDB_CHECK(mdb_cursor_open(iter_txn, dbi_, &cursor));

      int cursor_rc;
      while ((cursor_rc = mdb_cursor_get(cursor, &mdb_key, &mdb_val, MDB_NEXT)) == 0) {
          std::string_view key_view(static_cast<char*>(mdb_key.mv_data), mdb_key.mv_size);
          if (key_view == META_COUNT_KEY) continue;
          
          std::stringstream ss(std::string(static_cast<char*>(mdb_val.mv_data), mdb_val.mv_size));
          troy::Ciphertext val;
          obj_load(ss, val, context);
          processor(std::string(key_view), val);
      }
      if (cursor_rc != MDB_NOTFOUND) MDB_CHECK(cursor_rc);

      mdb_cursor_close(cursor);
      mdb_txn_abort(iter_txn);
  }

  void setCount(uint64_t count) {
    MDB_txn* count_txn; 
    MDB_val key, data;
    MDB_CHECK(mdb_txn_begin(env_, nullptr, 0, &count_txn));
    key.mv_size = std::strlen(META_COUNT_KEY); 
    key.mv_data = (void*)META_COUNT_KEY;
    data.mv_size = sizeof(uint64_t); 
    data.mv_data = (void*)&count;
    MDB_CHECK(mdb_put(count_txn, dbi_, &key, &data, 0));
    MDB_CHECK(mdb_txn_commit(count_txn));
  }

  uint64_t getCount() {
    MDB_txn* count_txn; 
    MDB_val key, data;
    MDB_CHECK(mdb_txn_begin(env_, nullptr, MDB_RDONLY, &count_txn));
    key.mv_size = std::strlen(META_COUNT_KEY); 
    key.mv_data = (void*)META_COUNT_KEY;
    int count_rc = mdb_get(count_txn, dbi_, &key, &data);
    if(count_rc == MDB_NOTFOUND) { 
      mdb_txn_abort(count_txn); 
      return 0; 
    }
    MDB_CHECK(count_rc);
    if(data.mv_size != sizeof(uint64_t)) { 
      mdb_txn_abort(count_txn); 
      throw std::runtime_error("META:COUNT size mismatch"); 
    }
    uint64_t c = 0; 
    std::memcpy(&c, data.mv_data, sizeof(uint64_t));
    mdb_txn_abort(count_txn);
    return c;
  }
  
  void storeCiphertext(const std::string& key_str, const troy::Ciphertext& ct, const troy::HeContextPointer& ctx) {
    std::ostringstream oss(std::ios::binary);
    obj_save(oss, ct, ctx);
    const std::string blob = oss.str();
    
    MDB_txn* cipher_txn; 
    MDB_val key, data;
    MDB_CHECK(mdb_txn_begin(env_, nullptr, 0, &cipher_txn));
    key.mv_size = key_str.size(); 
    key.mv_data = (void*)key_str.data();
    data.mv_size = blob.size(); 
    data.mv_data = (void*)blob.data();
    MDB_CHECK(mdb_put(cipher_txn, dbi_, &key, &data, 0));
    MDB_CHECK(mdb_txn_commit(cipher_txn));
  }
  
  std::optional<troy::Ciphertext> get(const std::string& key_str, const troy::HeContextPointer& ctx) {
      MDB_txn *cipher_get_txn; 
      MDB_val key, data;
      MDB_CHECK(mdb_txn_begin(env_, nullptr, MDB_RDONLY, &cipher_get_txn));
      key.mv_size = key_str.size(); 
      key.mv_data = (void*)key_str.data();
      int cipher_get_rc = mdb_get(cipher_get_txn, dbi_, &key, &data);

      if (cipher_get_rc == MDB_NOTFOUND) {
          mdb_txn_abort(cipher_get_txn);
          return std::nullopt;
      }
      MDB_CHECK(cipher_get_rc);

      std::stringstream ss(std::string(static_cast<char*>(data.mv_data), data.mv_size));
      troy::Ciphertext ct;
      obj_load(ss, ct, ctx);
      mdb_txn_abort(cipher_get_txn);
      return ct;
    }
  
  void storeCiphertextsBatch(const std::vector<std::pair<std::string, troy::Ciphertext>>& batch, const troy::HeContextPointer& ctx) {
      MDB_txn* batch_txn;
      MDB_CHECK(mdb_txn_begin(env_, nullptr, 0, &batch_txn));
      
      for (const auto& item : batch) {
          std::ostringstream oss(std::ios::binary);
          obj_save(oss, item.second, ctx);
          const std::string blob = oss.str();
          
          MDB_val key, data;
          key.mv_size = item.first.size(); 
          key.mv_data = (void*)item.first.data();
          data.mv_size = blob.size(); 
          data.mv_data = (void*)blob.data();
          MDB_CHECK(mdb_put(batch_txn, dbi_, &key, &data, 0));
      }
      MDB_CHECK(mdb_txn_commit(batch_txn));
  }
  
  // Delete a single ciphertext by key
  bool deleteCiphertext(const std::string& key_str) {
      MDB_txn* del_txn; 
      MDB_val key;
      
      try {
          MDB_CHECK(mdb_txn_begin(env_, nullptr, 0, &del_txn));
          key.mv_size = key_str.size(); 
          key.mv_data = (void*)key_str.data();
          
          int del_rc = mdb_del(del_txn, dbi_, &key, nullptr);
          
          if (del_rc == MDB_NOTFOUND) {
              mdb_txn_abort(del_txn);
              return false;  // Key not found
          }
          
          MDB_CHECK(del_rc);
          MDB_CHECK(mdb_txn_commit(del_txn));
          return true;  // Successfully deleted
          
      } catch (const std::exception& e) {
          if (del_txn) mdb_txn_abort(del_txn);
          std::cerr << "[LMDBCipherStore] Failed to delete key " << key_str << ": " << e.what() << std::endl;
          throw;
      }
  }
  
  // Delete multiple ciphertexts by keys (batch operation)
  std::pair<int, int> deleteCiphertextsBatch(const std::vector<std::string>& keys_to_delete) {
      if (keys_to_delete.empty()) {
          return {0, 0};
      }
      
      MDB_txn* batch_del_txn;
      int deleted_count = 0;
      int failed_count = 0;
      
      try {
          MDB_CHECK(mdb_txn_begin(env_, nullptr, 0, &batch_del_txn));
          
          for (const auto& key_str : keys_to_delete) {
              MDB_val key;
              key.mv_size = key_str.size();
              key.mv_data = (void*)key_str.data();
              
              int del_rc = mdb_del(batch_del_txn, dbi_, &key, nullptr);
              
              if (del_rc == MDB_SUCCESS) {
                  deleted_count++;
              } else if (del_rc == MDB_NOTFOUND) {
                  failed_count++;
                  std::cout << "[LMDBCipherStore] Key not found: " << key_str << std::endl;
              } else {
                  failed_count++;
                  std::cerr << "[LMDBCipherStore] Delete error for key " << key_str 
                            << ": " << mdb_strerror(del_rc) << std::endl;
              }
          }
          
          MDB_CHECK(mdb_txn_commit(batch_del_txn));
          std::cout << "[LMDBCipherStore] Batch delete completed: " << deleted_count 
                    << " deleted, " << failed_count << " failed" << std::endl;
          
          return {deleted_count, failed_count};
          
      } catch (const std::exception& e) {
          if (batch_del_txn) mdb_txn_abort(batch_del_txn);
          std::cerr << "[LMDBCipherStore] Batch delete transaction failed: " << e.what() << std::endl;
          throw;
      }
  }
  
private:
  MDB_env* env_{nullptr}; 
  MDB_dbi dbi_{0};
};

// =================== CKKS UTILS ===================
static inline void l2_normalize(std::vector<double>& v) {
    double s = 0.0;
    for(double x: v) s += x*x;
    s = std::sqrt(std::max(s, 1e-30));
    for(double& x: v) x /= s;
}

static troy::HeContextPointer make_context() {
  troy::EncryptionParameters parms(troy::SchemeType::CKKS);
  size_t poly_degree = 8192;
  parms.set_poly_modulus_degree(poly_degree);
  parms.set_coeff_modulus(troy::CoeffModulus::create(poly_degree, {60,40,40,60}));
  return troy::HeContext::create(parms, true, troy::SecurityLevel::Classical128);
}

static troy::Plaintext encode_vec_512(const troy::CKKSEncoder& encoder, const troy::HeContextPointer& ctx, const std::vector<double>& v) {
  size_t slots = encoder.slot_count();
  std::vector<std::complex<double>> buf(slots, {0.0, 0.0});
  for(size_t i = 0; i < DIM; ++i) buf[i] = std::complex<double>(v[i], 0.0);
  troy::Plaintext pt;
  encoder.encode_complex64_simd(buf, ctx->first_parms_id(), SCALE, pt);
  return pt;
}

#endif // COMMON_H

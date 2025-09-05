#include <grpcpp/grpcpp.h>
#include "facematch.grpc.pb.h"
#include "common.h" 

 #include <iomanip>
#include <thread>
#include <mutex>
#include <vector>
#include <atomic>
#include <chrono>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <map>
#include <optional>
#include <sstream>
#include <random>
#include <typeinfo>

#include "nlohmann/json.hpp"
using json = nlohmann::json;

// MongoDB includes
#include <mongocxx/client.hpp>
#include <mongocxx/instance.hpp>
#include <mongocxx/uri.hpp>
#include <mongocxx/database.hpp>
#include <mongocxx/collection.hpp>
#include <bsoncxx/json.hpp>
#include <bsoncxx/builder/stream/document.hpp>
#include <bsoncxx/builder/stream/array.hpp>

// =================== SHARED FILENAMES & PATHS ===================
const std::filesystem::path REQUESTS_FILE = "requests_queue.json";
const std::filesystem::path PROCESSING_FILE = "processing_log.json";
// ================================================================

// =================== CONFIGURATION CONSTANTS ===================
const double VERIFICATION_THRESHOLD = 0.75;  // Cosine similarity threshold - BELOW this = verified, ABOVE this = failed
const std::string MONGODB_URI = "mongodb+srv://aditya311001rj:face@cluster0.kdavbnj.mongodb.net/?retryWrites=true&w=majority&appName=Cluster0";
const std::string MONGODB_DB = "face_liveness";
// ================================================================

// =================== UTILITY FUNCTIONS ===================
std::string get_timestamp() {
    const auto now = std::chrono::system_clock::now();
    const auto now_as_time_t = std::chrono::system_clock::to_time_t(now);
    const auto now_ms = std::chrono::duration_cast<std::chrono::milliseconds>(now.time_since_epoch()) % 1000;
    std::stringstream ss;
    ss << std::put_time(std::localtime(&now_as_time_t), "%Y-%m-%d %H:%M:%S")
       << '.' << std::setfill('0') << std::setw(3) << now_ms.count();
    return ss.str();
}

std::string validate_request(const facematch::BatchRequest* request) {
    if (request->queries_size() == 0) {
        return "No queries provided";
    }
    
    if (request->queries_size() > 100) {  // Reasonable limit
        return "Too many queries (max 100 allowed)";
    }
    
    for (const auto& query : request->queries()) {
        // Validate user ID
        if (query.id().empty()) {
            return "Query ID cannot be empty";
        }
        
        if (query.id().length() > 100) {
            return "Query ID too long (max 100 characters)";
        }
        
        // Validate vector dimensions
        if (query.vector_size() != DIM) {
            return "Invalid vector dimensions: expected " + std::to_string(DIM) + 
                   ", got " + std::to_string(query.vector_size());
        }
        
        // Validate vector values
        for (float val : query.vector()) {
            if (!std::isfinite(val)) {
                return "Invalid vector values: contains NaN or infinity";
            }
        }
    }
    
    return "";  // Empty string means validation passed
}

std::string generate_job_id() {
    static const char alphanum[] = "0123456789abcdefghijklmnopqrstuvwxyz";
    std::string tmp_s;
    tmp_s.reserve(12);
    static thread_local std::mt19937 generator(std::random_device{}());
    std::uniform_int_distribution<int> distribution(0, sizeof(alphanum) - 2);
    for (int i = 0; i < 12; ++i) { tmp_s += alphanum[distribution(generator)]; }
    return "job-" + tmp_s;
}

static troy::Ciphertext sum_slots_pow2(troy::Evaluator& evaluator, const troy::GaloisKeys& gk, const troy::Ciphertext& in) {
    troy::Ciphertext acc = in;
    for (int step = 1; step < (int)DIM; step <<= 1) {
        troy::Ciphertext r = evaluator.rotate_vector_new(acc, step, gk);
        acc = evaluator.add_new(acc, r);
    }
    return acc;
}

// Global MongoDB instance - can only have one per application
static mongocxx::instance mongodb_instance{};

// MongoDB Operations
// Note: In this system, job_id is expected to be the same as phone_hash
// Verification Logic: similarity < threshold = verified (unique user)
//                    similarity >= threshold = failed (too similar to existing users)
void update_user_verification_status(const std::string& phone, const std::string& job_id, 
                                    double max_cosine_similarity, bool is_verified) {
    try {
        std::cout << "[MongoDB] Starting MongoDB operations..." << std::endl;
        
        mongocxx::client client{mongocxx::uri{MONGODB_URI}};
        std::cout << "[MongoDB] MongoDB client connected to: " << MONGODB_URI << std::endl;
        
        auto db = client[MONGODB_DB];
        std::cout << "[MongoDB] Using database: " << MONGODB_DB << std::endl;
        
        auto pending_collection = db["pending_registrations"];
        auto users_collection = db["users"];
        std::cout << "[MongoDB] Collections accessed: pending_registrations, users" << std::endl;

        std::cout << "[MongoDB] Updating verification status for phone_hash: " << phone 
                  << ", job_id: " << job_id << ", similarity: " << max_cosine_similarity 
                  << ", verified: " << (is_verified ? "true" : "false") 
                  << " (logic: similarity < 0.75 = verified, >= 0.75 = failed)" << std::endl;

        // Note: job_id is the same as phone_hash in this system
        std::cout << "[MongoDB] Note: job_id and phone_hash are the same: " << (phone == job_id ? "✅ MATCH" : "❌ MISMATCH") << std::endl;

        // First, let's check if the document exists
        using bsoncxx::builder::basic::kvp;
        using bsoncxx::builder::basic::make_document;
        
        // Since job_id = phone_hash, we can use either field for filtering
        auto filter_doc = make_document(
            kvp("phone_hash", phone)
        );
        
        std::cout << "[MongoDB] Filter criteria - phone_hash: '" << phone << "' (job_id same as phone_hash)" << std::endl;
        
        // Check if document exists first
        auto existing_doc = pending_collection.find_one(filter_doc.view());
        if (!existing_doc) {
            // Try alternative filters if first one fails
            std::cout << "[MongoDB] Document not found with phone_hash filter, trying job_id filter..." << std::endl;
            auto job_filter = make_document(kvp("job_id", job_id));
            existing_doc = pending_collection.find_one(job_filter.view());
            
            if (!existing_doc) {
                std::cout << "[MongoDB] Document not found with job_id filter, trying both fields..." << std::endl;
                auto both_filter = make_document(
                    kvp("phone_hash", phone),
                    kvp("job_id", job_id)
                );
                existing_doc = pending_collection.find_one(both_filter.view());
                if (existing_doc) {
                    std::cout << "[MongoDB] ✅ Found document using both phone_hash AND job_id filter" << std::endl;
                    filter_doc = both_filter; // Update filter for later use
                }
            } else {
                std::cout << "[MongoDB] ✅ Found document using job_id filter" << std::endl;
                filter_doc = job_filter; // Update filter for later use
            }
        }

        if (existing_doc) {
            std::cout << "[MongoDB] ✅ Found existing document in pending_registrations" << std::endl;
            auto doc_view = existing_doc->view();
            if (doc_view["phone_hash"]) {
                std::cout << "[MongoDB] Document phone_hash field: '" << doc_view["phone_hash"].get_string().value << "'" << std::endl;
            }
            if (doc_view["job_id"]) {
                std::cout << "[MongoDB] Document job_id field: '" << doc_view["job_id"].get_string().value << "'" << std::endl;
            }
            if (doc_view["status"]) {
                std::cout << "[MongoDB] Current status: '" << doc_view["status"].get_string().value << "'" << std::endl;
            }
        } else {
            std::cout << "[MongoDB] ❌ No document found with phone_hash='" << phone << "' and job_id='" << job_id << "'" << std::endl;
            
            // Let's check what documents exist in the collection
            auto cursor = pending_collection.find({});
            int count = 0;
            std::cout << "[MongoDB] Listing all documents in pending_registrations:" << std::endl;
            for (auto&& doc : cursor) {
                count++;
                if (count <= 5) { // Show first 5 documents
                    auto view = doc;
                    std::string doc_phone = view["phone_hash"] ? std::string(view["phone_hash"].get_string().value) : "N/A";
                    std::string doc_job_id = view["job_id"] ? std::string(view["job_id"].get_string().value) : "N/A";
                    std::string doc_status = view["status"] ? std::string(view["status"].get_string().value) : "N/A";
                    bool phone_job_match = (doc_phone == doc_job_id);
                    std::cout << "[MongoDB]   Doc " << count << ": phone_hash='" << doc_phone 
                              << "', job_id='" << doc_job_id << "', status='" << doc_status 
                              << "' (phone_hash=job_id: " << (phone_job_match ? "✅" : "❌") << ")" << std::endl;
                }
            }
            std::cout << "[MongoDB] Total documents in pending_registrations: " << count << std::endl;
            
            if (count == 0) {
                std::cout << "[MongoDB] ⚠️  pending_registrations collection is empty!" << std::endl;
            }
            return; // Don't continue if document doesn't exist
        }

        // Update pending_registrations status
        auto update_doc = make_document(
            kvp("$set", make_document(
                kvp("status", is_verified ? "verified" : "failed"),
                kvp("max_cosine_similarity", max_cosine_similarity)
            ))
        );

        std::cout << "[MongoDB] Attempting to update document..." << std::endl;
        auto update_result = pending_collection.update_one(filter_doc.view(), update_doc.view());
        
        if (update_result) {
            std::cout << "[MongoDB] Update operation completed. Modified count: " << update_result->modified_count() << std::endl;
            std::cout << "[MongoDB] Matched count: " << update_result->matched_count() << std::endl;
            
            if (update_result->modified_count() > 0) {
                std::cout << "[MongoDB] ✅ Successfully updated pending_registrations status" << std::endl;
            } else if (update_result->matched_count() > 0) {
                std::cout << "[MongoDB] ⚠️  Document matched but not modified (values might be the same)" << std::endl;
            } else {
                std::cout << "[MongoDB] ❌ No documents matched the filter criteria" << std::endl;
            }
        } else {
            std::cout << "[MongoDB] ❌ Update operation failed - no result returned" << std::endl;
            return;
        }

        // If verified, move user to main users collection
        if (is_verified) {
            std::cout << "[MongoDB] User is verified, moving to main users collection..." << std::endl;
            
            auto pending_user_opt = pending_collection.find_one(filter_doc.view());
            
            if (pending_user_opt) {
                std::cout << "[MongoDB] ✅ Retrieved user data from pending_registrations" << std::endl;
                auto pending_user = pending_user_opt->view();
                
                // Log what fields we found
                std::cout << "[MongoDB] User data fields found:" << std::endl;
                if (pending_user["uid"]) std::cout << "[MongoDB]   - uid: ✅" << std::endl;
                if (pending_user["rekognition_face_id"]) std::cout << "[MongoDB]   - rekognition_face_id: ✅" << std::endl;
                if (pending_user["liveness_score"]) std::cout << "[MongoDB]   - liveness_score: ✅" << std::endl;
                if (pending_user["s3_key"]) std::cout << "[MongoDB]   - s3_key: ✅" << std::endl;
                if (pending_user["created_at"]) std::cout << "[MongoDB]   - created_at: ✅" << std::endl;
                
                // Get current timestamp
                auto now = std::chrono::system_clock::now();
                auto timestamp = bsoncxx::types::b_date{now};
                
                // Create user document for main collection
                std::cout << "[MongoDB] Building user document for main collection..." << std::endl;
                auto user_data_builder = bsoncxx::builder::basic::document{};
                user_data_builder.append(
                    kvp("phone_hash", phone),
                    kvp("uid", pending_user["uid"].get_string().value),
                    kvp("rekognition_face_id", pending_user["rekognition_face_id"].get_string().value),
                    kvp("liveness_score", pending_user["liveness_score"].get_double().value),
                    kvp("status", "verified"),
                    kvp("last_seen", timestamp),
                    kvp("access_count", 1),
                    kvp("max_cosine_similarity", max_cosine_similarity),
                    kvp("created_at", pending_user["created_at"] ? 
                                     pending_user["created_at"].get_date() : timestamp)
                );
                
                // Add s3_key if exists
                if (pending_user["s3_key"]) {
                    std::cout << "[MongoDB] Adding s3_key to user document" << std::endl;
                    user_data_builder.append(kvp("s3_key", pending_user["s3_key"].get_string().value));
                }
                
                auto final_user_doc = user_data_builder.extract();
                std::cout << "[MongoDB] User document built successfully" << std::endl;

                // Insert/update in users collection
                auto user_filter = make_document(kvp("phone_hash", phone));
                auto upsert_doc = make_document(kvp("$set", final_user_doc));

                std::cout << "[MongoDB] Upserting user to main users collection..." << std::endl;
                mongocxx::options::update upsert_options;
                upsert_options.upsert(true);

                auto users_result = users_collection.update_one(user_filter.view(), upsert_doc.view(), upsert_options);
                
                if (users_result) {
                    std::cout << "[MongoDB] Users collection update completed." << std::endl;
                    std::cout << "[MongoDB] Users - Matched count: " << users_result->matched_count() << std::endl;
                    std::cout << "[MongoDB] Users - Modified count: " << users_result->modified_count() << std::endl;
                    std::cout << "[MongoDB] Users - Upserted ID: " << (users_result->upserted_id() ? "new document" : "existing document") << std::endl;
                    
                    if (users_result->modified_count() > 0 || users_result->upserted_id()) {
                        std::cout << "[MongoDB] ✅ Successfully added/updated user in main users collection" << std::endl;
                    } else {
                        std::cout << "[MongoDB] ⚠️  User document in users collection was not modified" << std::endl;
                    }
                } else {
                    std::cout << "[MongoDB] ❌ Failed to update users collection - no result returned" << std::endl;
                }
            } else {
                std::cout << "[MongoDB] ❌ Could not find pending user data for verified user" << std::endl;
            }
        } else {
            std::cout << "[MongoDB] User failed verification (similarity >= threshold - too similar to existing users), keeping in pending_registrations with failed status" << std::endl;
        }
        
        std::cout << "[MongoDB] MongoDB operations completed successfully" << std::endl;

    } catch (const std::exception& e) {
        std::cerr << "[MongoDB] ❌ Exception during MongoDB operations: " << e.what() << std::endl;
        std::cerr << "[MongoDB] Exception type: " << typeid(e).name() << std::endl;
    } catch (...) {
        std::cerr << "[MongoDB] ❌ Unknown exception occurred during MongoDB operations" << std::endl;
    }
}
// =========================================================

// =================== BACKGROUND PROCESSOR ===================
class Processor {
public:
    Processor(std::mutex& requests_mutex) 
        : requests_queue_mutex_(requests_mutex) {
        std::cout << "[Processor] Initializing..." << std::endl;
        
        if (!std::filesystem::exists(KEYS_PATH)) { throw std::runtime_error("Keys not found."); }
        context_ = make_context();
        encoder_ = std::make_unique<troy::CKKSEncoder>(context_);
        KeyBundle kb;
        std::ifstream ifs(KEYS_PATH, std::ios::binary);
        obj_load(ifs, kb.pk, context_); obj_load(ifs, kb.sk, context_); obj_load(ifs, kb.gk, context_); obj_load(ifs, kb.rk, context_);
        context_->to_device_inplace(); encoder_->to_device_inplace();
        kb.pk.to_device_inplace(); kb.sk.to_device_inplace(); kb.gk.to_device_inplace(); kb.rk.to_device_inplace();
        encryptor_ = std::make_unique<troy::Encryptor>(context_); encryptor_->set_public_key(kb.pk);
        evaluator_ = std::make_unique<troy::Evaluator>(context_);
        decryptor_ = std::make_unique<troy::Decryptor>(context_, kb.sk);
        rk_ = kb.rk; gk_ = kb.gk;
        store_ = std::make_unique<LMDBCipherStore>(LMDB_DIR);
        result_store_ = std::make_unique<LMDBResultStore>(RESULTS_DB_PATH);

        // Check database contents
        uint64_t db_count = store_->getCount();
        std::cout << "[Processor] Database contains " << db_count << " existing vectors" << std::endl;
        std::cout << "[Processor] Initialization complete." << std::endl;
    }

    void start() {
        stop_flag_.store(false);
        processor_thread_ = std::thread(&Processor::processing_loop, this);
    }

    void stop() {
        stop_flag_.store(true);
        if (processor_thread_.joinable()) {
            processor_thread_.join();
        }
        std::cout << "[Processor] Shutdown complete." << std::endl;
    }
    
    std::optional<std::string> get_result(const std::string& user_id) {
        return result_store_->get(user_id);
    }

private:
    json read_json_array_file(const std::filesystem::path& path) {
        std::ifstream file(path);
        if (!file.is_open() || file.peek() == std::ifstream::traits_type::eof()) {
            return json::array();
        }
        json data;
        file >> data;
        return data.is_array() ? data : json::array();
    }

    void processing_loop() {
        std::cout << "[Processor] Starting processing loop." << std::endl;
        while (!stop_flag_) {
            std::this_thread::sleep_for(std::chrono::seconds(2));
            
            json job_to_process;
            {
                std::lock_guard<std::mutex> lock(requests_queue_mutex_);
                json requests = read_json_array_file(REQUESTS_FILE);

                if (!requests.empty()) {
                    job_to_process = requests.front();
                    requests.erase(0);
                    std::ofstream ofs(REQUESTS_FILE);
                    ofs << std::setw(4) << requests << std::endl;
                    std::cout << "[Processor] Picked up job: " << job_to_process["job_id"] << std::endl;
                }
            } 

            if (!job_to_process.is_null()) {
                std::ofstream proc_ofs(PROCESSING_FILE);
                proc_ofs << std::setw(4) << job_to_process << std::endl;
                proc_ofs.close();
                json result = process_job(job_to_process);
                
                const std::string user_id = result["user_id"].get<std::string>();
                const std::string job_id = result["job_id"].get<std::string>();
                result_store_->store(user_id, result.dump(4));
                
                std::cout << "[Processor] Finished job: " << job_to_process["job_id"] 
                         << " for user: " << user_id << ". Result stored in LMDB." << std::endl;
                
                // Update MongoDB after successful LMDB storage
                if (result.contains("is_verified") && result.contains("max_cosine_similarity")) {
                    bool is_verified = result["is_verified"].get<bool>();
                    double max_similarity = result["max_cosine_similarity"].get<double>();
                    
                    // Note: In this system, job_id is the same as phone_hash (user_id)
                    std::cout << "[Processor] Updating MongoDB verification status for user: " 
                              << user_id << " (phone_hash = job_id)" << std::endl;
                    
                    update_user_verification_status(user_id, user_id, max_similarity, is_verified);
                    
                    std::cout << "[Processor] MongoDB operations completed for user: " << user_id << std::endl;
                } else {
                    std::cout << "[Processor] Warning: Missing verification data for MongoDB update" << std::endl;
                }
                std::ofstream(PROCESSING_FILE, std::ios::trunc).close();
            }
        }
    }

    json process_job(const json& job_data) {
        const std::string job_id = job_data.at("job_id").get<std::string>();
        
        try {
            std::cout << "[DEBUG] Starting process_job for: " << job_id << std::endl;
            
            if (!job_data.contains("queries") || !job_data["queries"].is_array()) {
                throw std::runtime_error("Invalid job data: missing or invalid queries array");
            }
            
            std::string user_id;
            if (!job_data.at("queries").empty()) {
                user_id = job_data.at("queries")[0].at("id").get<std::string>();
                std::cout << "[DEBUG] Extracted user_id: " << user_id << std::endl;
            } else {
                throw std::runtime_error("No queries found in job data");
            }
            
            std::map<std::string, json> final_results;
            std::vector<std::pair<std::string, troy::Ciphertext>> new_queries_to_store;
            std::map<std::string, troy::Ciphertext> query_cts_map;
            
            std::cout << "[DEBUG] Processing " << job_data.at("queries").size() << " queries" << std::endl;

            // Process each query
            for (size_t i = 0; i < job_data.at("queries").size(); ++i) {
                const auto& query_json = job_data.at("queries")[i];
                std::string query_id = query_json.at("id").get<std::string>();
                std::cout << "[DEBUG] Processing query " << (i+1) << "/" << job_data.at("queries").size() << ": " << query_id << std::endl;

                if (!query_json.contains("vector") || !query_json["vector"].is_array()) {
                    throw std::runtime_error("Invalid query: missing or invalid vector");
                }

                std::vector<double> q_vec;
                const auto& vec_json = query_json.at("vector");
                
                if (vec_json.size() != DIM) {
                    throw std::runtime_error("Vector dimension mismatch: expected " + 
                                           std::to_string(DIM) + ", got " + std::to_string(vec_json.size()));
                }
                
                q_vec.assign(vec_json.begin(), vec_json.end());
                l2_normalize(q_vec);
                
                troy::Plaintext q_pt = encode_vec_512(*encoder_, context_, q_vec);
                query_cts_map[query_id] = encryptor_->encrypt_asymmetric_new(q_pt);
                final_results[query_id] = {{"id", query_id}, {"max_cosine_similarity", -2.0}, {"is_returning", false}};
                
                std::cout << "[DEBUG] Query " << query_id << " processed successfully" << std::endl;
            }
            
            std::cout << "[DEBUG] All queries processed. Starting database lookups..." << std::endl;
            
            // Database lookup phase
            std::vector<std::string> slow_path_ids;
            for (const auto& query_json : job_data.at("queries")) {
                std::string query_id = query_json.at("id").get<std::string>();
                std::cout << "[DEBUG] Checking database for existing ciphertext: " << query_id << std::endl;
                
                if (auto stored_ct_opt = store_->get(query_id, context_)) {
                    std::cout << "[DEBUG] Found existing ciphertext for " << query_id << std::endl;
                    final_results[query_id]["is_returning"] = true;
                    
                    troy::Ciphertext& stored_ct = *stored_ct_opt;
                    troy::Ciphertext q_work = query_cts_map[query_id];
                    
                    if (stored_ct.parms_id() != q_work.parms_id()) {
                        evaluator_->mod_switch_to_inplace(q_work, stored_ct.parms_id());
                    }
                    
                    troy::Ciphertext prod = evaluator_->multiply_new(stored_ct, q_work);
                    prod = evaluator_->relinearize_new(prod, rk_);
                    prod = evaluator_->rescale_to_next_new(prod);
                    troy::Ciphertext sum_ct = sum_slots_pow2(*evaluator_, gk_, prod);
                    troy::Plaintext score_pt = decryptor_->decrypt_new(sum_ct);
                    auto decoded_vector = encoder_->decode_complex64_simd_new(score_pt);
                    final_results[query_id]["max_cosine_similarity"] = decoded_vector[0].real();
                    
                    std::cout << "[DEBUG] Computed similarity for existing user: " << query_id << std::endl;
                } else {
                    std::cout << "[DEBUG] No existing ciphertext found for " << query_id << std::endl;
                    slow_path_ids.push_back(query_id);
                    new_queries_to_store.emplace_back(query_id, query_cts_map[query_id]);
                }
            }
            
            // **THIS WAS THE MISSING PART!** - Compare new users against existing database
            if (!slow_path_ids.empty()) {
                std::cout << "[DEBUG] Starting database comparison for " << slow_path_ids.size() << " new users" << std::endl;
                
                uint64_t db_count = store_->getCount();
                std::cout << "[DEBUG] Database contains " << db_count << " existing ciphertexts" << std::endl;
                
                if (db_count > 0) {
                    std::atomic<size_t> comparison_count{0};
                    
                    store_->for_each(context_, [&](const std::string& db_key, troy::Ciphertext& db_encrypted) {
                        comparison_count++;
                        
                        
                        for (const auto& query_id : slow_path_ids) {
                            try {
                                troy::Ciphertext q_work = query_cts_map[query_id];
                                
                                // Ensure parameter compatibility
                                if (db_encrypted.parms_id() != q_work.parms_id()) {
                                    evaluator_->mod_switch_to_inplace(q_work, db_encrypted.parms_id());
                                }
                                
                                // Compute encrypted dot product
                                troy::Ciphertext prod = evaluator_->multiply_new(db_encrypted, q_work);
                                prod = evaluator_->relinearize_new(prod, rk_);
                                prod = evaluator_->rescale_to_next_new(prod);
                                
                                // Sum all slots to get final similarity
                                troy::Ciphertext sum_ct = sum_slots_pow2(*evaluator_, gk_, prod);
                                troy::Plaintext score_pt = decryptor_->decrypt_new(sum_ct);
                                auto decoded_vector = encoder_->decode_complex64_simd_new(score_pt);
                                double score = decoded_vector[0].real();
                                
                                
                                
                                // Update maximum similarity
                                if (score > final_results[query_id]["max_cosine_similarity"].get<double>()) {
                                    final_results[query_id]["max_cosine_similarity"] = score;
                                    
                                }
                                
                            } catch (const std::exception& e) {
                                std::cerr << "[ERROR] Similarity computation failed for " << query_id 
                                          << " vs " << db_key << ": " << e.what() << std::endl;
                            }
                        }
                    });
                    
                    std::cout << "[DEBUG] Completed " << comparison_count 
                              << " database comparisons for new users" << std::endl;
                } else {
                    std::cout << "[DEBUG] Database is empty - setting default similarity 0.0" << std::endl;
                    for (const auto& query_id : slow_path_ids) {
                        final_results[query_id]["max_cosine_similarity"] = 0.0;
                    }
                }
            }
            
            // Store new ciphertexts
            if (!new_queries_to_store.empty()) {
                std::cout << "[DEBUG] Storing " << new_queries_to_store.size() << " new ciphertexts" << std::endl;
                store_->storeCiphertextsBatch(new_queries_to_store, context_);
                
                uint64_t new_count = store_->getCount() + new_queries_to_store.size();
                store_->setCount(new_count);
                std::cout << "[DEBUG] Updated database count to: " << new_count << std::endl;
            }
            
            // Determine overall verification status based on max similarity
            // Logic: If max similarity >= threshold, it means too similar to existing users = FAILED
            //        If max similarity < threshold, it means unique user = VERIFIED
            double max_similarity = -2.0;
            for (const auto& pair : final_results) {
                double similarity = pair.second["max_cosine_similarity"].get<double>();
                if (similarity > max_similarity) {
                    max_similarity = similarity;
                }
            }
            
            bool is_verified = max_similarity < VERIFICATION_THRESHOLD;  // REVERSED: < instead of >=
            std::string verification_status = is_verified ? "verified" : "failed";
            
            std::cout << "[DEBUG] Max similarity: " << max_similarity 
                      << ", Threshold: " << VERIFICATION_THRESHOLD 
                      << ", Status: " << verification_status 
                      << " (< threshold = verified, >= threshold = failed)" << std::endl;

            // Build result JSON
            json result_json;
            result_json["job_id"] = job_id;
            result_json["user_id"] = user_id;
            result_json["status"] = "completed";
            result_json["verification_status"] = verification_status;
            result_json["max_cosine_similarity"] = max_similarity;
            result_json["is_verified"] = is_verified;
            result_json["completed_at"] = get_timestamp();
            result_json["results"] = json::array();
            for (const auto& pair : final_results) {
                result_json["results"].push_back(pair.second);
            }
            
            std::cout << "[DEBUG] Result JSON built successfully for " << job_id << std::endl;
            return result_json;
            
        } catch (const std::exception& e) {
            std::cerr << "[FATAL] Error in process_job for " << job_id << ": " << e.what() << std::endl;
            throw;
        }
    }

    troy::HeContextPointer context_;
    std::unique_ptr<troy::CKKSEncoder> encoder_;
    std::unique_ptr<troy::Encryptor> encryptor_;
    std::unique_ptr<troy::Evaluator> evaluator_;
    std::unique_ptr<troy::Decryptor> decryptor_;
    troy::RelinKeys rk_;
    troy::GaloisKeys gk_;
    std::unique_ptr<LMDBCipherStore> store_;
    std::unique_ptr<LMDBResultStore> result_store_;

    std::atomic<bool> stop_flag_{false};
    std::thread processor_thread_;
    std::mutex& requests_queue_mutex_;
};

// =================== GRPC SERVICE IMPLEMENTATION ===================
class FaceMatchServiceImpl final : public facematch::FaceMatch::Service {
public:
    FaceMatchServiceImpl() : processor_(requests_queue_mutex_) {
        processor_.start();
    }
    ~FaceMatchServiceImpl() {
        processor_.stop();
    }

private:
    json read_json_array_file(const std::filesystem::path& path) {
        std::ifstream file(path);
        if (!file.is_open() || file.peek() == std::ifstream::traits_type::eof()) {
            return json::array();
        }
        json data;
        file >> data;
        return data.is_array() ? data : json::array();
    }

    grpc::Status Search(grpc::ServerContext* context, const facematch::BatchRequest* request,
                        facematch::EnqueueResponse* response) override {
        
        std::string job_id = generate_job_id();
        
        std::string user_id = "unknown";
        if (request->queries_size() > 0) {
            user_id = request->queries(0).id();
        }
        
        std::cout << "[" << job_id << "] Received new request from user: " << user_id << ". Queuing..." << std::endl;

        try {
            std::string validation_error = validate_request(request);
            if (!validation_error.empty()) {
                // Return error message WITHOUT crashing server
                response->set_job_id("");
                response->set_message("❌ " + validation_error);
                std::cout << "[Server] Rejected invalid request: " << validation_error << std::endl;
                return grpc::Status::OK;  // Return OK status with error message
            }
            std::lock_guard<std::mutex> lock(requests_queue_mutex_);
            json requests = read_json_array_file(REQUESTS_FILE);
            json new_job_json;
            new_job_json["job_id"] = job_id;
            new_job_json["received_at"] = get_timestamp();
            new_job_json["queries"] = json::array();
            for (const auto& query : request->queries()) {
                new_job_json["queries"].push_back({
                    {"id", query.id()},
                    {"vector", std::vector<float>(query.vector().begin(), query.vector().end())}
                });
            }
            requests.push_back(new_job_json);
            std::ofstream ofs(REQUESTS_FILE);
            ofs << std::setw(4) << requests << std::endl;
            
            response->set_job_id(user_id);  
            response->set_message("Request queued successfully.");
            std::cout << "[" << job_id << "] Queued successfully for user: " << user_id 
                     << ". Sending user_id to client." << std::endl;
            return grpc::Status::OK;

        } catch (const std::exception& e) {
            std::cerr << "[" << job_id << "] FAILED to queue request: " << e.what() << std::endl;
            return grpc::Status(grpc::StatusCode::INTERNAL, "Failed to write request to queue.");
        }
    }

    grpc::Status GetResult(grpc::ServerContext* context, const facematch::ResultRequest* request,
                           facematch::JobResultResponse* response) override {

        const std::string& user_id = request->job_id();
        std::cout << "[Server] Received GetResult request for User ID: " << user_id << std::endl;

        response->set_job_id(user_id);
        
        try {
            auto result_json_str = processor_.get_result(user_id);

            if (result_json_str.has_value()) {
                std::cout << "[Server] Found result for user: " << user_id << std::endl;
                
                json result_data;
                try {
                    result_data = json::parse(result_json_str.value());
                } catch (const json::parse_error& e) {
                    std::cerr << "[Server] JSON parse error for user " << user_id << ": " << e.what() << std::endl;
                    return grpc::Status(grpc::StatusCode::INTERNAL, "Failed to parse result JSON");
                }
                
                response->set_status(facematch::JobResultResponse::COMPLETED);
                
                if (result_data.contains("results") && result_data["results"].is_array()) {
                    for (const auto& res_item : result_data["results"]) {
                        facematch::QueryResult* query_res = response->add_results();

                        if (res_item.contains("id") && res_item["id"].is_string()) {
                            query_res->set_id(res_item["id"].get<std::string>());
                        }
                        if (res_item.contains("max_cosine_similarity") && res_item["max_cosine_similarity"].is_number()) {
                            query_res->set_max_cosine_similarity(res_item["max_cosine_similarity"].get<double>());
                        }
                        if (res_item.contains("is_returning") && res_item["is_returning"].is_boolean()) {
                            query_res->set_is_returning(res_item["is_returning"].get<bool>());
                        }
                    }
                }
                std::cout << "[Server] Successfully processed result for user: " << user_id << std::endl;
            } else {
                std::cout << "[Server] Result not found for user: " << user_id << std::endl;
                response->set_status(facematch::JobResultResponse::NOT_FOUND);
            }
            
        } catch (const std::runtime_error& e) {
            std::cerr << "[Server] Runtime error in GetResult for user " << user_id << ": " << e.what() << std::endl;
            return grpc::Status(grpc::StatusCode::INTERNAL, "Database operation failed");
        } catch (const std::exception& e) {
            std::cerr << "[Server] Exception in GetResult for user " << user_id << ": " << e.what() << std::endl;
            return grpc::Status(grpc::StatusCode::INTERNAL, "Server-side exception occurred");
        } catch (...) {
            std::cerr << "[Server] Unknown error in GetResult for user " << user_id << std::endl;
            return grpc::Status(grpc::StatusCode::INTERNAL, "Unknown server-side error");
        }

        return grpc::Status::OK;
    }

    std::mutex requests_queue_mutex_;
    Processor processor_;
};

// =================== MAIN SERVER FUNCTION ===================
void RunServer() {
    std::string server_address("0.0.0.0:50051");
    FaceMatchServiceImpl service;
    grpc::ServerBuilder builder;
    builder.AddListeningPort(server_address, grpc::InsecureServerCredentials());
    builder.RegisterService(&service);
    std::unique_ptr<grpc::Server> server(builder.BuildAndStart());
    std::cout << "✅ FaceMatch Server listening on " << server_address << std::endl;
    server->Wait();
}

int main(int argc, char** argv) {
    try {
        RunServer();
    } catch (const std::exception& e) {
        std::cerr << "❌ SERVER FAILED: " << e.what() << std::endl;
        return 1;
    }
    return 0;
}

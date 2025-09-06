#include "mongodb_operations.h"

#include <iostream>
#include <sstream>
#include <iomanip>
#include <chrono>
#include <typeinfo>

// MongoDB includes
#include <mongocxx/client.hpp>
#include <mongocxx/instance.hpp>
#include <mongocxx/uri.hpp>
#include <mongocxx/database.hpp>
#include <mongocxx/collection.hpp>
#include <mongocxx/options/update.hpp>
#include <bsoncxx/json.hpp>
#include <bsoncxx/builder/stream/document.hpp>
#include <bsoncxx/builder/stream/array.hpp>
#include <bsoncxx/builder/basic/document.hpp>
#include <bsoncxx/builder/basic/kvp.hpp>

// Static member definition
std::unique_ptr<mongocxx::v_noabi::instance> MongoDBOperations::mongodb_instance_ = nullptr;

MongoDBOperations::MongoDBOperations(const std::string& mongodb_uri, const std::string& database_name)
    : mongodb_uri_(mongodb_uri), database_name_(database_name) {
    
    std::cout << "[MongoDB] Initializing MongoDB operations handler..." << std::endl;
    
    // Initialize the MongoDB instance if not already done (only one per application)
    if (!mongodb_instance_) {
        mongodb_instance_ = std::make_unique<mongocxx::instance>();
        std::cout << "[MongoDB] MongoDB instance initialized" << std::endl;
    }
    
    initializeConnection();
    
    std::cout << "[MongoDB] MongoDB operations handler ready" << std::endl;
}

MongoDBOperations::~MongoDBOperations() {
    std::cout << "[MongoDB] MongoDB operations handler shutting down..." << std::endl;
    client_.reset();
}

void MongoDBOperations::initializeConnection() {
    try {
        client_ = std::make_unique<mongocxx::client>(mongocxx::uri{mongodb_uri_});
        std::cout << "[MongoDB] Connected to MongoDB at: " << mongodb_uri_ << std::endl;
        
        // Test the connection
        auto admin = (*client_)["admin"];
        auto ping_result = admin.run_command(bsoncxx::builder::basic::make_document(
            bsoncxx::builder::basic::kvp("ping", 1)
        ));
        
        std::cout << "[MongoDB] Connection test successful" << std::endl;
        
    } catch (const std::exception& e) {
        std::cerr << "[MongoDB] Failed to initialize MongoDB connection: " << e.what() << std::endl;
        throw std::runtime_error("MongoDB connection initialization failed: " + std::string(e.what()));
    }
}

std::string MongoDBOperations::getCurrentTimestamp() {
    const auto now = std::chrono::system_clock::now();
    const auto now_as_time_t = std::chrono::system_clock::to_time_t(now);
    const auto now_ms = std::chrono::duration_cast<std::chrono::milliseconds>(now.time_since_epoch()) % 1000;
    std::stringstream ss;
    ss << std::put_time(std::localtime(&now_as_time_t), "%Y-%m-%d %H:%M:%S")
       << '.' << std::setfill('0') << std::setw(3) << now_ms.count();
    return ss.str();
}

void MongoDBOperations::updateUserVerificationStatus(
    const std::string& phone_hash,
    const std::string& job_id,
    double max_cosine_similarity,
    bool is_verified,
    double verification_threshold) {
    
    try {
        std::cout << "[MongoDB] Starting user verification status update..." << std::endl;
        
        auto db = (*client_)[database_name_];
        std::cout << "[MongoDB] Using database: " << database_name_ << std::endl;
        
        auto pending_collection = db["pending_registrations"];
        auto users_collection = db["users"];
        std::cout << "[MongoDB] Collections accessed: pending_registrations, users" << std::endl;

        std::cout << "[MongoDB] Updating verification status for phone_hash: " << phone_hash 
                  << ", job_id: " << job_id << ", similarity: " << max_cosine_similarity 
                  << ", verified: " << (is_verified ? "true" : "false") 
                  << " (logic: similarity < " << verification_threshold << " = verified, >= " << verification_threshold << " = failed)" << std::endl;

        // Note: job_id is the same as phone_hash in this system
        std::cout << "[MongoDB] Note: job_id and phone_hash are the same: " << (phone_hash == job_id ? "✅ MATCH" : "❌ MISMATCH") << std::endl;

        // First, let's check if the document exists
        using bsoncxx::builder::basic::kvp;
        using bsoncxx::builder::basic::make_document;
        
        // Since job_id = phone_hash, we can use either field for filtering
        auto filter_doc = make_document(
            kvp("phone_hash", phone_hash)
        );
        
        std::cout << "[MongoDB] Filter criteria - phone_hash: '" << phone_hash << "' (job_id same as phone_hash)" << std::endl;
        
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
                    kvp("phone_hash", phone_hash),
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
            std::cout << "[MongoDB] ❌ No document found with phone_hash='" << phone_hash << "' and job_id='" << job_id << "'" << std::endl;
            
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
                    kvp("phone_hash", phone_hash),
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
                auto user_filter = make_document(kvp("phone_hash", phone_hash));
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
        
        std::cout << "[MongoDB] User verification status update completed successfully" << std::endl;

    } catch (const std::exception& e) {
        std::cerr << "[MongoDB] ❌ Exception during verification status update: " << e.what() << std::endl;
        std::cerr << "[MongoDB] Exception type: " << typeid(e).name() << std::endl;
        throw; // Re-throw to let caller handle
    } catch (...) {
        std::cerr << "[MongoDB] ❌ Unknown exception occurred during verification status update" << std::endl;
        throw; // Re-throw to let caller handle
    }
}

bool MongoDBOperations::userExists(const std::string& phone_hash) {
    try {
        auto db = (*client_)[database_name_];
        auto users_collection = db["users"];
        
        using bsoncxx::builder::basic::kvp;
        using bsoncxx::builder::basic::make_document;
        
        auto filter = make_document(kvp("phone_hash", phone_hash));
        auto result = users_collection.find_one(filter.view());
        
        return result.has_value();
        
    } catch (const std::exception& e) {
        std::cerr << "[MongoDB] Error checking user existence: " << e.what() << std::endl;
        return false;
    }
}

std::string MongoDBOperations::getUserInfo(const std::string& phone_hash) {
    try {
        auto db = (*client_)[database_name_];
        auto users_collection = db["users"];
        
        using bsoncxx::builder::basic::kvp;
        using bsoncxx::builder::basic::make_document;
        
        auto filter = make_document(kvp("phone_hash", phone_hash));
        auto result = users_collection.find_one(filter.view());
        
        if (result) {
            return bsoncxx::to_json(result->view());
        }
        
        return "";
        
    } catch (const std::exception& e) {
        std::cerr << "[MongoDB] Error getting user info: " << e.what() << std::endl;
        return "";
    }
}

bool MongoDBOperations::updateUserLastSeen(const std::string& phone_hash) {
    try {
        auto db = (*client_)[database_name_];
        auto users_collection = db["users"];
        
        using bsoncxx::builder::basic::kvp;
        using bsoncxx::builder::basic::make_document;
        
        auto now = std::chrono::system_clock::now();
        auto timestamp = bsoncxx::types::b_date{now};
        
        auto filter = make_document(kvp("phone_hash", phone_hash));
        auto update = make_document(
            kvp("$set", make_document(kvp("last_seen", timestamp))),
            kvp("$inc", make_document(kvp("access_count", 1)))
        );
        
        auto result = users_collection.update_one(filter.view(), update.view());
        
        return result && result->modified_count() > 0;
        
    } catch (const std::exception& e) {
        std::cerr << "[MongoDB] Error updating user last seen: " << e.what() << std::endl;
        return false;
    }
}

std::string MongoDBOperations::getPendingRegistration(const std::string& phone_hash) {
    try {
        auto db = (*client_)[database_name_];
        auto pending_collection = db["pending_registrations"];
        
        using bsoncxx::builder::basic::kvp;
        using bsoncxx::builder::basic::make_document;
        
        auto filter = make_document(kvp("phone_hash", phone_hash));
        auto result = pending_collection.find_one(filter.view());
        
        if (result) {
            return bsoncxx::to_json(result->view());
        }
        
        return "";
        
    } catch (const std::exception& e) {
        std::cerr << "[MongoDB] Error getting pending registration: " << e.what() << std::endl;
        return "";
    }
}

bool MongoDBOperations::testConnection() {
    try {
        if (!client_) {
            initializeConnection();
        }
        
        auto admin = (*client_)["admin"];
        auto ping_result = admin.run_command(bsoncxx::builder::basic::make_document(
            bsoncxx::builder::basic::kvp("ping", 1)
        ));
        
        std::cout << "[MongoDB] Connection test successful" << std::endl;
        return true;
        
    } catch (const std::exception& e) {
        std::cerr << "[MongoDB] Connection test failed: " << e.what() << std::endl;
        return false;
    }
}

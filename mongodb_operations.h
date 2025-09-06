#pragma once

#include <string>
#include <memory>

// MongoDB forward declarations - using full namespace to avoid conflicts
namespace mongocxx {
    namespace v_noabi {
        class client;
        class instance;
    }
}

/**
 * MongoDB Operations Handler
 * 
 * This class encapsulates all MongoDB operations for the face verification system.
 * It handles user verification status updates, moving users between collections,
 * and maintaining the database state.
 */
class MongoDBOperations {
public:
    /**
     * Constructor
     * @param mongodb_uri The MongoDB connection URI
     * @param database_name The name of the database to use
     */
    MongoDBOperations(const std::string& mongodb_uri, const std::string& database_name);
    
    /**
     * Destructor
     */
    ~MongoDBOperations();
    
    /**
     * Update user verification status in MongoDB
     * 
     * This function performs the following operations:
     * 1. Updates the verification status in pending_registrations collection
     * 2. If verified, moves the user to the main users collection
     * 3. Updates access counts and timestamps
     * 
     * @param phone_hash The hashed phone number (used as primary identifier)
     * @param job_id The job identifier (should match phone_hash in current system)
     * @param max_cosine_similarity The maximum similarity score computed
     * @param is_verified Whether the user passed verification (similarity < threshold)
     * @param verification_threshold The threshold used for verification decision
     */
    void updateUserVerificationStatus(
        const std::string& phone_hash,
        const std::string& job_id,
        double max_cosine_similarity,
        bool is_verified,
        double verification_threshold = 0.75
    );
    
    /**
     * Check if a user exists in the main users collection
     * @param phone_hash The hashed phone number to search for
     * @return true if user exists, false otherwise
     */
    bool userExists(const std::string& phone_hash);
    
    /**
     * Get user information from the main users collection
     * @param phone_hash The hashed phone number to search for
     * @return JSON string with user data, or empty string if not found
     */
    std::string getUserInfo(const std::string& phone_hash);
    
    /**
     * Update user's last seen timestamp and increment access count
     * @param phone_hash The hashed phone number
     * @return true if update was successful
     */
    bool updateUserLastSeen(const std::string& phone_hash);
    
    /**
     * Get pending registration information
     * @param phone_hash The hashed phone number to search for
     * @return JSON string with pending registration data, or empty string if not found
     */
    std::string getPendingRegistration(const std::string& phone_hash);
    
    /**
     * Test database connectivity
     * @return true if connection is successful, false otherwise
     */
    bool testConnection();

private:
    std::string mongodb_uri_;
    std::string database_name_;
    
    // Using unique_ptr to avoid including heavy MongoDB headers in this file
    std::unique_ptr<mongocxx::v_noabi::client> client_;
    
    // Static instance pointer for MongoDB driver (only one allowed per application)
    static std::unique_ptr<mongocxx::v_noabi::instance> mongodb_instance_;
    
    /**
     * Initialize MongoDB connection
     * @throws std::runtime_error if connection fails
     */
    void initializeConnection();
    
    /**
     * Get current timestamp as a string
     * @return Formatted timestamp string
     */
    std::string getCurrentTimestamp();
};

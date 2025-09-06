#include "troy.h"
#include <iostream>
#include <vector>
#include <set>
#include <map>
#include <algorithm>
#include <iomanip>
#include <sstream>
#include <regex>
#include "common.h"

// =================== UTILITY FUNCTIONS ===================
bool is_numeric_key(const std::string& key) {
    return std::all_of(key.begin(), key.end(), ::isdigit);
}

bool starts_with(const std::string& str, const std::string& prefix) {
    return str.size() >= prefix.size() && str.substr(0, prefix.size()) == prefix;
}

bool matches_pattern(const std::string& key, const std::string& pattern) {
    try {
        std::regex regex_pattern(pattern);
        return std::regex_match(key, regex_pattern);
    } catch (const std::regex_error& e) {
        std::cerr << "❌ Invalid regex pattern: " << e.what() << std::endl;
        return false;
    }
}

std::string get_user_input(const std::string& prompt) {
    std::cout << prompt << ": ";
    std::string input;
    std::getline(std::cin, input);
    return input;
}

bool confirm_action(const std::string& message) {
    std::string response = get_user_input(message + " (yes/no)");
    return response == "yes" || response == "YES" || response == "y" || response == "Y";
}

// =================== ENHANCED LMDB INSPECTOR ===================
class LMDBInspector {
private:
    std::unique_ptr<LMDBCipherStore> store_;
    troy::HeContextPointer context_;
    std::vector<std::string> all_keys_;
    
public:
    explicit LMDBInspector(const std::string& db_path) {
        std::cout << "🔍 Initializing LMDB Inspector..." << std::endl;
        
        if (!std::filesystem::exists(db_path)) {
            throw std::runtime_error("LMDB database not found at: " + db_path);
        }
        
        // Initialize context
        context_ = make_context();
        
        // Connect to store
        store_ = std::make_unique<LMDBCipherStore>(db_path);
        
        // Load all keys
        refresh_keys();
        std::cout << "✅ Inspector initialized. Found " << all_keys_.size() << " total keys." << std::endl;
    }
    
    void refresh_keys() {
        all_keys_.clear();
        
        store_->for_each(context_, [this](const std::string& key, troy::Ciphertext& value) {
            all_keys_.push_back(key);
        });
        
        // Sort keys for better display
        std::sort(all_keys_.begin(), all_keys_.end(), [](const std::string& a, const std::string& b) {
            // Try to sort numerically if both are numeric
            if (is_numeric_key(a) && is_numeric_key(b)) {
                return std::stoi(a) < std::stoi(b);
            }
            return a < b;
        });
    }
    
    void show_database_overview() {
        std::cout << "\n" << std::string(60, '=') << std::endl;
        std::cout << "📊 DATABASE OVERVIEW" << std::endl;
        std::cout << std::string(60, '=') << std::endl;
        
        uint64_t stored_count = store_->getCount();
        std::cout << "📁 Database Path: " << LMDB_DIR << std::endl;
        std::cout << "🔢 Stored Count (metadata): " << stored_count << std::endl;
        std::cout << "🗝️  Actual Keys Found: " << all_keys_.size() << std::endl;
        
        if (all_keys_.empty()) {
            std::cout << "💭 Database is empty." << std::endl;
            return;
        }
        
        // Analyze key patterns
        std::map<std::string, int> key_type_stats;
        std::set<std::string> prefixes;
        
        int numeric_keys = 0;
        int hash_like_keys = 0;
        int other_keys = 0;
        
        for (const auto& key : all_keys_) {
            if (is_numeric_key(key)) {
                numeric_keys++;
                key_type_stats["numeric"]++;
            } else if (key.length() > 10 && key.find_first_of("abcdef0123456789") != std::string::npos) {
                hash_like_keys++;
                key_type_stats["hash-like"]++;
            } else {
                other_keys++;
                key_type_stats["other"]++;
            }
            
            // Collect prefixes (first 3 chars)
            if (key.length() >= 3) {
                prefixes.insert(key.substr(0, 3));
            }
        }
        
        std::cout << "\n📊 KEY TYPE ANALYSIS:" << std::endl;
        std::cout << "  📍 Numeric keys (0,1,2...): " << numeric_keys << std::endl;
        std::cout << "  🔤 Hash-like keys: " << hash_like_keys << std::endl;
        std::cout << "  🏷️  Other keys: " << other_keys << std::endl;
        
        std::cout << "\n🏷️  COMMON PREFIXES (first 3 chars):" << std::endl;
        int prefix_count = 0;
        for (const auto& prefix : prefixes) {
            if (prefix_count++ >= 10) {
                std::cout << "  ... and " << (prefixes.size() - 10) << " more" << std::endl;
                break;
            }
            std::cout << "  '" << prefix << "'" << std::endl;
        }
        
        std::cout << "\n📋 SAMPLE KEYS:" << std::endl;
        for (size_t i = 0; i < std::min((size_t)10, all_keys_.size()); i++) {
            std::cout << "  [" << std::setw(4) << i << "] " << all_keys_[i] << std::endl;
        }
        if (all_keys_.size() > 10) {
            std::cout << "  ... and " << (all_keys_.size() - 10) << " more" << std::endl;
        }
    }
    
    void list_keys_by_filter(const std::string& filter_type, const std::string& filter_value) {
        std::vector<std::string> matching_keys;
        
        for (const auto& key : all_keys_) {
            bool matches = false;
            
            if (filter_type == "all") {
                matches = true;
            } else if (filter_type == "prefix") {
                matches = starts_with(key, filter_value);
            } else if (filter_type == "numeric") {
                matches = is_numeric_key(key);
            } else if (filter_type == "regex") {
                matches = matches_pattern(key, filter_value);
            } else if (filter_type == "contains") {
                matches = key.find(filter_value) != std::string::npos;
            }
            
            if (matches) {
                matching_keys.push_back(key);
            }
        }
        
        std::cout << "\n🎯 FILTER RESULTS (" << filter_type << ": '" << filter_value << "')" << std::endl;
        std::cout << "Found " << matching_keys.size() << " matching keys:" << std::endl;
        
        if (matching_keys.empty()) {
            std::cout << "💭 No keys match this filter." << std::endl;
            return;
        }
        
        // Show all if few, or first/last if many
        if (matching_keys.size() <= 50) {
            for (size_t i = 0; i < matching_keys.size(); i++) {
                std::cout << "  [" << std::setw(4) << i << "] " << matching_keys[i] << std::endl;
            }
        } else {
            std::cout << "📋 First 25 matches:" << std::endl;
            for (size_t i = 0; i < 25; i++) {
                std::cout << "  [" << std::setw(4) << i << "] " << matching_keys[i] << std::endl;
            }
            std::cout << "  ..." << std::endl;
            std::cout << "📋 Last 25 matches:" << std::endl;
            for (size_t i = matching_keys.size() - 25; i < matching_keys.size(); i++) {
                std::cout << "  [" << std::setw(4) << i << "] " << matching_keys[i] << std::endl;
            }
        }
    }
    
    bool delete_keys_by_filter(const std::string& filter_type, const std::string& filter_value, bool dry_run = true) {
        std::vector<std::string> keys_to_delete;
        
        for (const auto& key : all_keys_) {
            bool matches = false;
            
            if (filter_type == "all") {
                matches = true;
            } else if (filter_type == "prefix") {
                matches = starts_with(key, filter_value);
            } else if (filter_type == "numeric") {
                matches = is_numeric_key(key);
            } else if (filter_type == "regex") {
                matches = matches_pattern(key, filter_value);
            } else if (filter_type == "contains") {
                matches = key.find(filter_value) != std::string::npos;
            }
            
            if (matches) {
                keys_to_delete.push_back(key);
            }
        }
        
        if (keys_to_delete.empty()) {
            std::cout << "💭 No keys match the deletion criteria." << std::endl;
            return false;
        }
        
        std::cout << "\n⚠️  DELETION PREVIEW" << std::endl;
        std::cout << "Filter: " << filter_type << " = '" << filter_value << "'" << std::endl;
        std::cout << "Keys to delete: " << keys_to_delete.size() << "/" << all_keys_.size() << std::endl;
        
        if (dry_run) {
            std::cout << "\n🔍 DRY RUN - Keys that would be deleted:" << std::endl;
            if (keys_to_delete.size() <= 20) {
                for (const auto& key : keys_to_delete) {
                    std::cout << "  🗑️  " << key << std::endl;
                }
            } else {
                std::cout << "  First 10:" << std::endl;
                for (size_t i = 0; i < 10; i++) {
                    std::cout << "    🗑️  " << keys_to_delete[i] << std::endl;
                }
                std::cout << "  ..." << std::endl;
                std::cout << "  Last 10:" << std::endl;
                for (size_t i = keys_to_delete.size() - 10; i < keys_to_delete.size(); i++) {
                    std::cout << "    🗑️  " << keys_to_delete[i] << std::endl;
                }
            }
            return true;
        }
        
        // Safety check - prevent accidental deletion of everything
        if (keys_to_delete.size() == all_keys_.size()) {
            std::cout << "\n❌ SAFETY CHECK FAILED!" << std::endl;
            std::cout << "This would delete ALL keys in the database!" << std::endl;
            std::cout << "This operation is not allowed by this script." << std::endl;
            return false;
        }
        
        if (keys_to_delete.size() > all_keys_.size() * 0.8) {
            std::cout << "\n⚠️  WARNING: This would delete " 
                      << std::fixed << std::setprecision(1) 
                      << (keys_to_delete.size() * 100.0 / all_keys_.size()) 
                      << "% of all keys!" << std::endl;
            
            if (!confirm_action("Are you absolutely sure you want to continue")) {
                std::cout << "❌ Deletion cancelled." << std::endl;
                return false;
            }
        }
        
        std::cout << "\n🚨 FINAL CONFIRMATION REQUIRED!" << std::endl;
        std::cout << "This will PERMANENTLY DELETE " << keys_to_delete.size() << " keys." << std::endl;
        std::cout << "Type 'DELETE' to confirm (case sensitive): ";
        
        std::string confirmation;
        std::getline(std::cin, confirmation);
        
        if (confirmation != "DELETE") {
            std::cout << "❌ Deletion cancelled. Confirmation phrase did not match." << std::endl;
            return false;
        }
        
        // Perform actual deletion
        std::cout << "\n🗑️  Deleting keys..." << std::endl;
        
        try {
            // Use batch deletion for efficiency
            auto [deleted_count, failed_count] = store_->deleteCiphertextsBatch(keys_to_delete);
            
            std::cout << "\n✅ DELETION COMPLETED!" << std::endl;
            std::cout << "🗑️  Successfully deleted: " << deleted_count << " keys" << std::endl;
            std::cout << "❌ Failed to delete: " << failed_count << " keys" << std::endl;
            std::cout << "📊 Total processed: " << (deleted_count + failed_count) << "/" << keys_to_delete.size() << std::endl;
            
            if (deleted_count > 0) {
                // Update the stored count
                uint64_t new_count = store_->getCount() - deleted_count;
                store_->setCount(new_count);
                std::cout << "📊 Updated database count to: " << new_count << std::endl;
                
                // Refresh our key cache
                refresh_keys();
                std::cout << "🔄 Key cache refreshed. Now showing " << all_keys_.size() << " keys." << std::endl;
            }
            
            return deleted_count > 0;
            
        } catch (const std::exception& e) {
            std::cerr << "❌ DELETION FAILED: " << e.what() << std::endl;
            return false;
        }
    }
    
    void interactive_menu() {
        while (true) {
            std::cout << "\n" << std::string(60, '=') << std::endl;
            std::cout << "🧹 LMDB CLEANING TOOL - MAIN MENU" << std::endl;
            std::cout << std::string(60, '=') << std::endl;
            std::cout << "1. Show database overview" << std::endl;
            std::cout << "2. List all keys" << std::endl;
            std::cout << "3. Filter keys by prefix" << std::endl;
            std::cout << "4. Filter numeric keys (test vectors)" << std::endl;
            std::cout << "5. Filter keys by pattern/regex" << std::endl;
            std::cout << "6. Filter keys containing text" << std::endl;
            std::cout << "7. Preview deletion (dry run)" << std::endl;
            std::cout << "8. Actually delete keys (DANGEROUS!)" << std::endl;
            std::cout << "9. Refresh key cache" << std::endl;
            std::cout << "0. Exit" << std::endl;
            
            std::string choice = get_user_input("Enter your choice");
            
            try {
                if (choice == "1") {
                    show_database_overview();
                } else if (choice == "2") {
                    list_keys_by_filter("all", "");
                } else if (choice == "3") {
                    std::string prefix = get_user_input("Enter prefix to filter by");
                    list_keys_by_filter("prefix", prefix);
                } else if (choice == "4") {
                    list_keys_by_filter("numeric", "");
                } else if (choice == "5") {
                    std::string pattern = get_user_input("Enter regex pattern");
                    list_keys_by_filter("regex", pattern);
                } else if (choice == "6") {
                    std::string text = get_user_input("Enter text to search for");
                    list_keys_by_filter("contains", text);
                } else if (choice == "7") {
                    std::string filter_type = get_user_input("Filter type (prefix/numeric/regex/contains)");
                    std::string filter_value = "";
                    if (filter_type != "numeric") {
                        filter_value = get_user_input("Filter value");
                    }
                    delete_keys_by_filter(filter_type, filter_value, true);  // dry run
                } else if (choice == "8") {
                    std::cout << "\n⚠️  DANGER ZONE - ACTUAL DELETION!" << std::endl;
                    std::string filter_type = get_user_input("Filter type (prefix/numeric/regex/contains)");
                    std::string filter_value = "";
                    if (filter_type != "numeric") {
                        filter_value = get_user_input("Filter value");
                    }
                    delete_keys_by_filter(filter_type, filter_value, false);  // actual deletion
                } else if (choice == "9") {
                    std::cout << "🔄 Refreshing key cache..." << std::endl;
                    refresh_keys();
                    std::cout << "✅ Cache refreshed. Found " << all_keys_.size() << " keys." << std::endl;
                } else if (choice == "0") {
                    std::cout << "👋 Goodbye!" << std::endl;
                    break;
                } else {
                    std::cout << "❌ Invalid choice. Please try again." << std::endl;
                }
            } catch (const std::exception& e) {
                std::cerr << "❌ Error: " << e.what() << std::endl;
            }
        }
    }
};

// =================== MAIN FUNCTION ===================
int main() {
    std::cout << "🧹 LMDB Database Cleaning Tool" << std::endl;
    std::cout << "Database location: " << LMDB_DIR << std::endl;
    std::cout << "⚠️  WARNING: This tool can delete data permanently!" << std::endl;
    std::cout << "⚠️  Always run dry runs first and backup important data!" << std::endl;
    
    if (!confirm_action("Do you want to continue")) {
        std::cout << "❌ Exiting." << std::endl;
        return 0;
    }
    
    try {
        LMDBInspector inspector(LMDB_DIR);
        inspector.interactive_menu();
        
    } catch (const std::exception& e) {
        std::cerr << "❌ FATAL ERROR: " << e.what() << std::endl;
        return 1;
    }
    
    return 0;
}

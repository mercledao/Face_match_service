import grpc
import uuid
import random
import time

# Import the generated classes
import facematch_pb2
import facematch_pb2_grpc

# --- Configuration ---
SERVER_ADDRESS = 'localhost:50051'
VECTOR_DIM = 512
DETERMINISTIC_SEED = 963

def generate_deterministic_vector():
    """
    Generates the same 512d vector every time by seeding the random generator.
    """
    random.seed(DETERMINISTIC_SEED)
    return [random.uniform(0.0, 1.0) for _ in range(VECTOR_DIM)]

def run_deterministic_test():
    """
    Complete async workflow test:
    1. Sends deterministic vector to server
    2. Waits for processing
    3. Fetches and displays the final result
    """
    print(f"Connecting to server at {SERVER_ADDRESS}...")
    
    with grpc.insecure_channel(SERVER_ADDRESS) as channel:
        stub = facematch_pb2_grpc.FaceMatchStub(channel)
        
        # 1. Use consistent user ID for deterministic testing
        user_id = f"deterministic-user-{DETERMINISTIC_SEED}"
        print(f"Testing with user ID: {user_id}")

        # 2. Create the query using deterministic vector
        the_vector = generate_deterministic_vector()
        query_list = [
            facematch_pb2.Query(
                id=user_id, 
                vector=the_vector,
                platform_id="deterministic_platform"
            )
        ]

        # 3. Send the request
        request = facematch_pb2.BatchRequest(queries=query_list)
        print("Sending deterministic 512d vector to server...")
        
        try:
            # Send request and get immediate response
            response = stub.Search(request, timeout=10)
            
            print("\n--- SERVER RESPONSE ---")
            print("✅ Request successfully queued by server")
            print(f"   Message: '{response.message}'")
            print(f"   User ID: {response.job_id}")
            print("-----------------------")
            
            # 4. Wait for server processing
            print("\n⏳ Waiting for server to process the request...")
            time.sleep(15)  # Adjust based on your server's processing time
            
            # 5. Fetch the result
            print("📥 Fetching result from server...")
            result_request = facematch_pb2.ResultRequest(job_id=user_id)
            result_response = stub.GetResult(result_request)
            
            # 6. Display results
            if result_response.status == facematch_pb2.JobResultResponse.COMPLETED:
                print("\n🎯 --- FACE MATCHING RESULT ---")
                for res in result_response.results:
                    print(f"User ID: {res.id}")
                    print(f"Is Returning User: {res.is_returning}")
                    print(f"Max Cosine Similarity: {res.max_cosine_similarity:.6f}")
                    
                    # Analysis
                    if res.is_returning:
                        if abs(res.max_cosine_similarity - 1.0) < 0.01:
                            print("✅ Perfect match - same user returning!")
                        else:
                            print("✅ Returning user detected")
                    else:
                        print(f"🆕 New user - best match similarity: {res.max_cosine_similarity:.6f}")
                        
                print("-------------------------------")
                
            elif result_response.status == facematch_pb2.JobResultResponse.NOT_FOUND:
                print("⏱️ Result not ready yet. Try running again or increase wait time.")
                
            else:
                print(f"❓ Unexpected status: {result_response.status}")

        except grpc.RpcError as e:
            print(f"❌ RPC failed with code '{e.code()}': {e.details()}")
            print("Please ensure the C++ server is running and accessible.")

def run_multiple_tests():
    """
    Run the same test multiple times to verify deterministic behavior
    """
    print("🔄 Running multiple deterministic tests...")
    
    for i in range(3):
        print(f"\n{'='*50}")
        print(f"TEST RUN #{i+1}")
        print(f"{'='*50}")
        run_deterministic_test()
        
        if i < 2:  # Don't wait after the last test
            print("\n⏸️ Waiting 10 seconds before next test...")
            time.sleep(10)

if __name__ == '__main__':
    print("🧪 DETERMINISTIC FACE MATCHING CLIENT")
    print("="*50)
    
    choice = input("Choose test mode:\n1. Single test\n2. Multiple tests (3 runs)\nEnter (1 or 2): ").strip()
    
    if choice == '2':
        run_multiple_tests()
    else:
        run_deterministic_test()
    
    print("\n🏁 Testing completed!")

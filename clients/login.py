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

def generate_random_vector():
    """Generates a normalized 512d random vector."""
    vec = [random.uniform(-1.0, 1.0) for _ in range(VECTOR_DIM)]
    norm = sum(x*x for x in vec) ** 0.5
    # Avoid division by zero for an all-zero vector
    return [x / norm for x in vec] if norm > 0 else vec

def send_request(query_id, vector, timeout=10):
    """
    Connects to the server, sends a single query, and returns the assigned job_id.
    """
    print(f"  -> Sending request for ID: {query_id}")
    try:
        with grpc.insecure_channel(SERVER_ADDRESS) as channel:
            stub = facematch_pb2_grpc.FaceMatchStub(channel)
            query = facematch_pb2.Query(id=query_id, vector=vector, platform_id="login_platform")
            request = facematch_pb2.BatchRequest(queries=[query])
            
            # The response is now an EnqueueResponse
            response = stub.Search(request, timeout=timeout)
            
            if response and response.job_id:
                print(f"   [Client] ✅ Request queued successfully. Job ID: {response.job_id}")
                return response.job_id
            else:
                print("   [Client] ❌ Server returned an invalid response.")
                return None
    except grpc.RpcError as e:
        print(f"   [Client] ❌ RPC failed: {e.code()} - {e.details()}")
        return None

def run_tests():
    """
    Initiates two test cases for the fast-path logic and instructs the user
    on how to manually verify the results from the server's output file.
    """
    
    print("\n" + "="*60)
    print("  Test 1: Same ID, Same Vector (Expect: High Similarity)")
    print("="*60)
    
    test1_id = f"test1-match-{uuid.uuid4()}"
    test1_vector = generate_random_vector()
    
    print("\n[Step 1.1] Sending the vector for the first time to register it.")
    send_request(test1_id, test1_vector)
    
    print("\n[Step 1.2] Waiting 5 seconds for the server to process and save the vector...")
    time.sleep(5)
    
    print("\n[Step 1.3] Sending the exact same ID and vector again.")
    print("             Server should use the 'fast path' for a returning user.")
    job_id_to_check_1 = send_request(test1_id, test1_vector)
    
    print("\n" + "-"*25 + " VERIFICATION " + "-"*25)
    if job_id_to_check_1:
        print("ACTION REQUIRED: Check the 'results_store.json' file on the server.")
        print(f"Find the entry with 'job_id': '{job_id_to_check_1}'.")
        print("EXPECTATION: 'is_returning' should be TRUE and 'max_cosine_similarity' should be ~1.0.")
    else:
        print("❌ FAILED: Could not get a Job ID for the verification step.")

    # --- Test 2 ---

    print("\n" + "="*60)
    print("  Test 2: Same ID, Different Vector (Expect: Low Similarity)")
    print("="*60)
    
    test2_id = f"test2-mismatch-{uuid.uuid4()}"
    vector_A = generate_random_vector()
    vector_B = generate_random_vector()

    print("\n[Step 2.1] Sending Vector A with a new ID to register it.")
    send_request(test2_id, vector_A)

    print("\n[Step 2.2] Waiting 5 seconds for the server's writer thread...")
    time.sleep(5)

    print("\n[Step 2.3] Sending the same ID but with a completely different vector (Vector B).")
    print("             Server should use the 'fast path' and find a non-match.")
    job_id_to_check_2 = send_request(test2_id, vector_B)

    print("\n" + "-"*25 + " VERIFICATION " + "-"*25)
    if job_id_to_check_2:
        print("ACTION REQUIRED: Check the 'results_store.json' file on the server.")
        print(f"Find the entry with 'job_id': '{job_id_to_check_2}'.")
        print("EXPECTATION: 'is_returning' should be TRUE and 'max_cosine_similarity' should be a LOW value (not close to 1.0).")
    else:
        print("❌ FAILED: Could not get a Job ID for the verification step.")

    print("\n" + "="*60)
    print("  All test sequences sent.")
    print("="*60)


if __name__ == '__main__':
    run_tests()
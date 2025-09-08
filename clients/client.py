import grpc
import uuid
import random
import time

# Import the generated classes
import facematch_pb2
import facematch_pb2_grpc

# --- Configuration ---
SERVER_ADDRESS = 'localhost:50052'
VECTOR_DIM = 512

def run_full_workflow_test():
    """
    Tests the full asynchronous workflow:
    1. Submits a job via Search RPC with a user_id.
    2. Receives the same user_id back from server.
    3. Waits for processing.
    4. Fetches the result via GetResult RPC using user_id.
    """
    print(f"Connecting to server at {SERVER_ADDRESS}...")
    with grpc.insecure_channel(SERVER_ADDRESS) as channel:
        stub = facematch_pb2_grpc.FaceMatchStub(channel)
        
        # --- Step 1: Generate user ID and submit job ---
        user_id = f"user-{uuid.uuid4()}"
        print(f"\n[Phase 1] Submitting a new search job for User ID: {user_id}")
        
        query = facematch_pb2.Query(
            id=user_id,  # Use user_id as the query ID
            vector=[random.uniform(0.0, 1.0) for _ in range(VECTOR_DIM)],
            platform_id="test_platform"
        )
        search_request = facematch_pb2.BatchRequest(queries=[query])
        
        try:
            enqueue_response = stub.Search(search_request)
            returned_user_id = enqueue_response.job_id  # This is actually user_id from server
            if not returned_user_id:
                print("❌ FAILED: Server did not return a valid user_id.")
                return
            
            # Verify that server returned the same user_id we sent
            if returned_user_id == user_id:
                print(f"✅ Job submitted successfully. Server confirmed User ID: {returned_user_id}")
            else:
                print(f"⚠️  WARNING: Server returned different ID. Sent: {user_id}, Received: {returned_user_id}")
                user_id = returned_user_id  # Use server's response for consistency
                
        except grpc.RpcError as e:
            print(f"❌ FAILED to submit job: {e.details()}")
            return
            
        # --- Step 2: Wait for processing ---
        print(f"\n[Phase 2] Waiting for the server to process the job for User ID: {user_id}...")
        time.sleep(20)  # Wait for processing
        
        # --- Step 3: Fetch the result using user_id ---
        print(f"\n[Phase 3] Fetching result for User ID: {user_id}...")
        result_request = facematch_pb2.ResultRequest(job_id=user_id)  # Field name is job_id but contains user_id

        try:
            result_response = stub.GetResult(result_request)
            
            status_str = facematch_pb2.JobResultResponse.Status.Name(result_response.status)
            print(f"✅ Received response. Status: {status_str}")

            if result_response.status == facematch_pb2.JobResultResponse.COMPLETED:
                print("\n--- Final Results ---")
                for res in result_response.results:
                    print(f"  Query ID: {res.id}")
                    print(f"    - Is Returning User: {res.is_returning}")
                    print(f"    - Max Cosine Similarity: {res.max_cosine_similarity:.6f}")
                print("---------------------")
            elif result_response.status == facematch_pb2.JobResultResponse.NOT_FOUND:
                print("   The result is not ready yet or the User ID is invalid.")
                print("   Try running the request again after some time.")
            
        except grpc.RpcError as e:
            print(f"❌ FAILED to get result: {e.details()}")

def run_multiple_users_test():
    """
    Test with multiple users to verify the user_id based storage works correctly.
    """
    print(f"Connecting to server at {SERVER_ADDRESS} for multi-user test...")
    with grpc.insecure_channel(SERVER_ADDRESS) as channel:
        stub = facematch_pb2_grpc.FaceMatchStub(channel)
        
        user_ids = []
        
        # Submit jobs for 3 different users
        for i in range(50):
            user_id = f"test-user-{i+1}-{uuid.uuid4().hex[:8]}"
            user_ids.append(user_id)
            
            print(f"\n[Multi-User Test] Submitting job for User: {user_id}")
            
            query = facematch_pb2.Query(
                id=user_id,
                vector=[random.uniform(0.0, 1.0) for _ in range(VECTOR_DIM)],
                platform_id="test_platform_2"
            )
            search_request = facematch_pb2.BatchRequest(queries=[query])
            
            try:
                enqueue_response = stub.Search(search_request)
                print(f"✅ Job submitted for {user_id}")
            except grpc.RpcError as e:
                print(f"❌ FAILED to submit job for {user_id}: {e.details()}")
                continue
        
        # Wait for all jobs to process
        print(f"\n[Multi-User Test] Waiting 25 seconds for all jobs to process...")
        time.sleep(200)
        
        # Fetch results for each user
        for user_id in user_ids:
            print(f"\n[Multi-User Test] Fetching result for User: {user_id}")
            result_request = facematch_pb2.ResultRequest(job_id=user_id)
            
            try:
                result_response = stub.GetResult(result_request)
                status_str = facematch_pb2.JobResultResponse.Status.Name(result_response.status)
                
                if result_response.status == facematch_pb2.JobResultResponse.COMPLETED:
                    print(f"✅ {user_id}: {status_str} - {len(result_response.results)} results")
                    for res in result_response.results:
                        print(f"    Query {res.id}: Similarity={res.max_cosine_similarity:.4f}, Returning={res.is_returning}")
                else:
                    print(f"⚠️  {user_id}: {status_str}")
                    
            except grpc.RpcError as e:
                print(f"❌ FAILED to get result for {user_id}: {e.details()}")

if __name__ == '__main__':
    print("=== FaceMatch Client Test ===")
    print("1. Single User Workflow Test")
    print("2. Multiple Users Test")
    
    choice = input("\nEnter choice (1 or 2, default=1): ").strip()
    
    if choice == '2':
        run_multiple_users_test()
    else:
        run_full_workflow_test()
    
    print("\n=== Test Complete ===")

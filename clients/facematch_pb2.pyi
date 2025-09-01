from google.protobuf.internal import containers as _containers
from google.protobuf.internal import enum_type_wrapper as _enum_type_wrapper
from google.protobuf import descriptor as _descriptor
from google.protobuf import message as _message
from collections.abc import Iterable as _Iterable, Mapping as _Mapping
from typing import ClassVar as _ClassVar, Optional as _Optional, Union as _Union

DESCRIPTOR: _descriptor.FileDescriptor

class Query(_message.Message):
    __slots__ = ("id", "vector")
    ID_FIELD_NUMBER: _ClassVar[int]
    VECTOR_FIELD_NUMBER: _ClassVar[int]
    id: str
    vector: _containers.RepeatedScalarFieldContainer[float]
    def __init__(self, id: _Optional[str] = ..., vector: _Optional[_Iterable[float]] = ...) -> None: ...

class BatchRequest(_message.Message):
    __slots__ = ("queries",)
    QUERIES_FIELD_NUMBER: _ClassVar[int]
    queries: _containers.RepeatedCompositeFieldContainer[Query]
    def __init__(self, queries: _Optional[_Iterable[_Union[Query, _Mapping]]] = ...) -> None: ...

class EnqueueResponse(_message.Message):
    __slots__ = ("job_id", "message")
    JOB_ID_FIELD_NUMBER: _ClassVar[int]
    MESSAGE_FIELD_NUMBER: _ClassVar[int]
    job_id: str
    message: str
    def __init__(self, job_id: _Optional[str] = ..., message: _Optional[str] = ...) -> None: ...

class ResultRequest(_message.Message):
    __slots__ = ("job_id",)
    JOB_ID_FIELD_NUMBER: _ClassVar[int]
    job_id: str
    def __init__(self, job_id: _Optional[str] = ...) -> None: ...

class QueryResult(_message.Message):
    __slots__ = ("id", "max_cosine_similarity", "is_returning")
    ID_FIELD_NUMBER: _ClassVar[int]
    MAX_COSINE_SIMILARITY_FIELD_NUMBER: _ClassVar[int]
    IS_RETURNING_FIELD_NUMBER: _ClassVar[int]
    id: str
    max_cosine_similarity: float
    is_returning: bool
    def __init__(self, id: _Optional[str] = ..., max_cosine_similarity: _Optional[float] = ..., is_returning: bool = ...) -> None: ...

class JobResultResponse(_message.Message):
    __slots__ = ("job_id", "status", "results")
    class Status(int, metaclass=_enum_type_wrapper.EnumTypeWrapper):
        __slots__ = ()
        UNKNOWN: _ClassVar[JobResultResponse.Status]
        COMPLETED: _ClassVar[JobResultResponse.Status]
        PENDING: _ClassVar[JobResultResponse.Status]
        NOT_FOUND: _ClassVar[JobResultResponse.Status]
    UNKNOWN: JobResultResponse.Status
    COMPLETED: JobResultResponse.Status
    PENDING: JobResultResponse.Status
    NOT_FOUND: JobResultResponse.Status
    JOB_ID_FIELD_NUMBER: _ClassVar[int]
    STATUS_FIELD_NUMBER: _ClassVar[int]
    RESULTS_FIELD_NUMBER: _ClassVar[int]
    job_id: str
    status: JobResultResponse.Status
    results: _containers.RepeatedCompositeFieldContainer[QueryResult]
    def __init__(self, job_id: _Optional[str] = ..., status: _Optional[_Union[JobResultResponse.Status, str]] = ..., results: _Optional[_Iterable[_Union[QueryResult, _Mapping]]] = ...) -> None: ...

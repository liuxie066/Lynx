class FinsError(Exception):
    def __init__(self, status, code, message, hint="", data=None):
        super().__init__(message)
        self.status, self.code, self.hint, self.data = status, code, hint, data

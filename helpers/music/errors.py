class Failure(Exception):
    def __init__(self, code):
        self.code = code
